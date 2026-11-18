import Darwin
import Foundation

public struct BsdtarEntry: Sendable, Equatable {
    public let path: String
    public let size: UInt64
    public let modificationDate: Date?
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let isEncrypted: Bool
    public let isLatin1FallbackName: Bool
    public var isIndividuallyExtractable: Bool { !isLatin1FallbackName }

    public init(path: String, size: UInt64, modificationDate: Date?, isDirectory: Bool,
                isSymlink: Bool, isEncrypted: Bool = false, isLatin1FallbackName: Bool = false) {
        self.path = path
        self.size = size
        self.modificationDate = modificationDate
        self.isDirectory = isDirectory
        self.isSymlink = isSymlink
        self.isEncrypted = isEncrypted
        self.isLatin1FallbackName = isLatin1FallbackName
    }
}

/// Read-only adapter for formats supported by the system bsdtar executable.
public struct BsdtarArchiveReader: ArchiveReader, Sendable {
    public let url: URL
    public let format: ArchiveFormat
    public let entries: [BsdtarEntry]

    public init(url: URL, format: ArchiveFormat) throws {
        guard format == .tar || Self.isProcessBacked(format) else {
            throw ArchiveProviderError.unsupportedFormat(format.rawValue)
        }
        self.url = url
        self.format = format
        do {
            let listing = try ProcessGroupRunner.run(
                executable: "/usr/bin/tar",
                arguments: ["-cf", "-", "--format=mtree", "--options=!all,type,size,time,mode", "@\(url.path)"]
            )
            entries = try Self.parseMtree(listing)
        } catch let error as ProcessGroupRunnerError {
            let message = error.localizedDescription
            if message.localizedCaseInsensitiveContains("password")
                || message.localizedCaseInsensitiveContains("encrypted")
                || message.localizedCaseInsensitiveContains("passphrase") {
                throw ArchiveError.encrypted(url.lastPathComponent)
            }
            if message.localizedCaseInsensitiveContains("support")
                || message.localizedCaseInsensitiveContains("format") {
                throw ArchiveProviderError.unsupportedFormat(format.rawValue)
            }
            throw error
        }
    }

    public func children(of path: String) -> [BsdtarEntry] {
        let prefix = path.isEmpty ? "" : path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/"
        var children: [String: BsdtarEntry] = [:]
        for entry in entries where entry.path.hasPrefix(prefix) {
            let remainder = String(entry.path.dropFirst(prefix.count))
            guard !remainder.isEmpty else { continue }
            let component = remainder.split(separator: "/").first.map(String.init) ?? remainder
            let childPath = prefix + component
            if remainder == component || remainder == component + "/" {
                children[component] = entry
            } else if children[component] == nil {
                children[component] = BsdtarEntry(path: childPath + "/", size: 0, modificationDate: nil,
                                                  isDirectory: true, isSymlink: false)
            }
        }
        return children.values.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    public func extract(
        _ selected: [BsdtarEntry]?,
        to destination: URL,
        conflict _: ArchiveConflictPolicy,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)?
    ) throws -> ArchiveExtractionResult {
        let extractAll = selected == nil
        let chosen = selected ?? entries
        if !extractAll, let entry = chosen.first(where: \.isLatin1FallbackName) {
            throw ArchiveError.unsupportedEntry(
                String(localized: "\(entry.path) has a non-UTF-8 name shown using a Latin-1 fallback. Extract the whole archive instead.", bundle: .main, comment: "Archive entry extraction error.")
            )
        }
        try ArchiveStagingDirectory.prepare(destination)
        var extracted: [String] = []
        var patterns: [String] = []
        let symlinkPaths = Set(entries.filter(\.isSymlink).map(\.path))
        var seen = Set<String>()
        for entry in chosen {
            try Task.checkCancellation()
            let path = try Self.safeRelative(entry.path)
            guard !path.isEmpty, seen.insert(path).inserted else { continue }
            var ancestor = ""
            for component in path.split(separator: "/").dropLast() {
                ancestor = ancestor.isEmpty ? String(component) : ancestor + "/" + component
                guard !symlinkPaths.contains(ancestor) else {
                    throw TarArchiveError.unsafePath(entry.path)
                }
            }
            guard !entry.isEncrypted else { throw ArchiveError.encrypted(path) }
            if !extractAll { patterns.append(Self.escapePattern(path)) }
            extracted.append(path)
            progress?(path, 0, entry.size)
        }
        guard extractAll ? !chosen.isEmpty : !patterns.isEmpty else {
            return ArchiveExtractionResult(extracted: [], skipped: [])
        }
        // bsdtar writes by path: an automation API operation does not start it.
        try PathWritingTool.requireUserOperation(to: .extract, url)
        var arguments = ["-xf", url.path, "-C", destination.path, "--no-same-owner", "--no-same-permissions"]
        if extractAll, entries.contains(where: \.isLatin1FallbackName) {
            arguments.append("--options=hdrcharset=ISO-8859-1")
        }
        if !extractAll { arguments.append("--"); arguments.append(contentsOf: patterns) }
        // The tool writes by path. When it has exited, also after a failure, what it was asked
        // to make is recorded in the work folder this extraction is for: an entry with a path
        // and a kind the archive lists, and for a file the size it lists. Anything else that
        // is in the folder by then is not the extraction's. A selected folder is extracted
        // with everything the archive lists below it.
        let adoptExtracted = {
            if extractAll, entries.contains(where: \.isLatin1FallbackName) {
                // Names that are not UTF-8 are listed in another form than they are written in.
                StagedEntry.recording?.adoptAll(below: destination)
            } else {
                let selected = Set(extracted)
                let listed = extractAll ? entries : entries.filter { entry in
                    let path = entry.path.hasSuffix("/") ? String(entry.path.dropLast()) : entry.path
                    return selected.contains(path) || selected.contains { path.hasPrefix($0 + "/") }
                }
                StagedEntry.recording?.adopt(listed.map {
                    StagedEntry.Expected(path: $0.path, kind: $0.isDirectory ? .folder : $0.isSymlink ? .link : .file,
                                         size: $0.size > 0 ? $0.size : nil)
                }, below: destination)
            }
        }
        do {
            defer { adoptExtracted() }
            _ = try ProcessGroupRunner.run(executable: "/usr/bin/tar", arguments: arguments, outputLimit: 1024 * 1024)
        } catch let error as ProcessGroupRunnerError {
            // What was extracted so far stays in `destination`, the caller's staging folder,
            // which the caller removes: it knows which folder it created there.
            let message = error.localizedDescription
            if message.localizedCaseInsensitiveContains("password")
                || message.localizedCaseInsensitiveContains("encrypted")
                || message.localizedCaseInsensitiveContains("passphrase") {
                throw ArchiveError.encrypted(url.lastPathComponent)
            }
            throw error
        }
        for entry in chosen where extracted.contains(entry.path) {
            progress?(entry.path, entry.size, entry.size)
        }
        return ArchiveExtractionResult(extracted: extracted, skipped: [])
    }

    public static func isProcessBacked(_ format: ArchiveFormat) -> Bool {
        switch format {
        case .sevenZip, .rar, .rar5, .iso9660, .cab, .lzh, .xar, .cpio, .ar,
             .tarGzip, .tarXZ, .tarBzip2: true
        case .zip, .tar, .gzip, .xz, .bzip2: false
        }
    }

    private struct MtreeToken {
        let value: String
        let isLatin1Fallback: Bool
    }

    private static func parseMtree(_ data: Data) throws -> [BsdtarEntry] {
        guard let text = String(data: data, encoding: .utf8) else {
            throw TarArchiveError.invalidArchive("mtree listing is not valid UTF-8")
        }
        var entries: [BsdtarEntry] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let raw = String(line)
            guard !raw.isEmpty, !raw.hasPrefix("#") else { continue }
            let tokens = try tokenizeMtree(raw)
            guard let encodedPath = tokens.first else { continue }
            var path = encodedPath.value
            if path.hasPrefix("./") { path.removeFirst(2) }
            let safePath = try safeRelative(path)
            var attributes: [String: String] = [:]
            for token in tokens.dropFirst() {
                let value = token.value
                guard let equals = value.firstIndex(of: "=") else { continue }
                attributes[String(value[..<equals])] = String(value[value.index(after: equals)...])
            }
            let type = attributes["type"] ?? "file"
            let isDirectory = type == "dir"
            let isSymlink = type == "link" || type == "symlink"
            let size = UInt64(attributes["size"] ?? "0") ?? 0
            let modified = attributes["time"].flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
            entries.append(BsdtarEntry(
                path: safePath + (isDirectory && !safePath.isEmpty ? "/" : ""),
                size: size, modificationDate: modified, isDirectory: isDirectory,
                isSymlink: isSymlink, isLatin1FallbackName: encodedPath.isLatin1Fallback
            ))
        }
        return entries
    }

    private static func tokenizeMtree(_ line: String) throws -> [MtreeToken] {
        let input = Array(line.utf8)
        var tokens: [MtreeToken] = []
        var bytes: [UInt8] = []
        var index = 0
        while index < input.count {
            let byte = input[index]
            if byte == 32 || byte == 9 {
                if !bytes.isEmpty {
                    tokens.append(try decodeMtreeToken(bytes))
                    bytes.removeAll(keepingCapacity: true)
                }
                index += 1
                continue
            }
            if byte == 92 {
                index += 1
                guard index < input.count else { throw TarArchiveError.invalidArchive("invalid mtree escape") }
                let first = input[index]
                if first >= 48 && first <= 55 {
                    var octal: UInt32 = 0
                    var digits = 0
                    while index < input.count, digits < 3 {
                        let digit = input[index]
                        guard digit >= 48 && digit <= 55 else { break }
                        octal = octal * 8 + UInt32(digit - 48)
                        digits += 1
                        index += 1
                    }
                    bytes.append(UInt8(truncatingIfNeeded: octal))
                    continue
                }
                bytes.append(first)
                index += 1
                continue
            }
            bytes.append(byte)
            index += 1
        }
        if !bytes.isEmpty { tokens.append(try decodeMtreeToken(bytes)) }
        return tokens
    }

    private static func decodeMtreeToken(_ bytes: [UInt8]) throws -> MtreeToken {
        if let value = String(bytes: bytes, encoding: .utf8) {
            return MtreeToken(value: value, isLatin1Fallback: false)
        }
        guard let value = String(bytes: bytes, encoding: .isoLatin1) else {
            throw TarArchiveError.invalidArchive("mtree token cannot be decoded")
        }
        return MtreeToken(value: value, isLatin1Fallback: true)
    }

    private static func escapePattern(_ path: String) -> String {
        path.reduce(into: "") { result, character in
            if ["\\", "*", "?", "["].contains(String(character)) {
                result.append("\\")
            }
            result.append(character)
        }
    }

    private static func safeRelative(_ path: String) throws -> String {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0"), !components.contains("..") else {
            throw TarArchiveError.unsafePath(path)
        }
        return components.filter { !$0.isEmpty && $0 != "." }.joined(separator: "/")
    }
}
public enum BsdtarArchiveWriter: ArchiveWriter {
    public static func create(
        from sources: [URL],
        at stagedURL: URL,
        options: ArchivePackOptions,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)? = nil
    ) throws -> ArchiveCreationResult {
        guard [.tarGzip, .tarXZ, .tarBzip2, .sevenZip].contains(options.format) else {
            throw ArchiveProviderError.unsupportedFormat(options.format.rawValue)
        }
        guard !sources.isEmpty else {
            throw ArchiveError.invalidArchive("no source items were selected")
        }
        let urls = sources.map(\.standardizedFileURL)
        let root = commonDirectory(of: urls)
        // The tool writes the archive to its standard output, which is the staged file this
        // process creates under a name that must be unused. It is given no path to write to,
        // so what it wrote is in that file, whatever takes the file's name meanwhile.
        var arguments: [String]
        switch options.format {
        case .tarGzip:
            arguments = ["-czf", "-"]
        case .tarXZ:
            arguments = ["-cJf", "-"]
        case .tarBzip2:
            arguments = ["-cjf", "-"]
        case .sevenZip:
            arguments = ["-cf", "-", "--format=7zip"]
        default:
            throw ArchiveProviderError.unsupportedFormat(options.format.rawValue)
        }
        arguments.append("--disable-copyfile")
        if !options.includeSubdirectories {
            arguments.append("--no-recursion")
        }
        arguments.append(contentsOf: ["-C", root.path, "--"])
        let paths = urls.map { url -> String in
            let relative = String(url.path.dropFirst(root.path == "/" ? 1 : root.path.count + 1))
            return "./" + relative
        }
        arguments.append(contentsOf: paths)
        let (descriptor, created) = try StagedEntry.createFile(at: stagedURL, mode: 0o644)
        defer { _ = close(descriptor) }
        do {
            // As before, the archive is judged by what was written, not by the tool's exit status.
            let run = try ProcessGroupRunner.runToDescriptor(executable: "/usr/bin/tar", arguments: arguments, output: descriptor,
                                                             errorLimit: 1024 * 1024)
            if run.outputTruncated { throw ProcessGroupRunnerError.outputTooLarge }
            try Task.checkCancellation()
            // The format is read from the file that was written, not from what has its name.
            let written = try StagedEntry.openCreated(stagedURL, created)
            defer { try? written.close() }
            let prefix = try written.read(upToCount: 32_774) ?? Data()
            guard ArchiveFormat.detect(data: prefix, fileExtension: options.format.filenameExtension) == options.format else {
                throw ArchiveError.invalidArchive("created output does not match \(options.format.rawValue)")
            }
        } catch {
            // An unfinished archive is removed while its name still holds the file created here.
            throw LocalFileOperations.discarding(stagedURL, created: created, after: error)
        }
        var info = stat()
        let outputSize = fstat(descriptor, &info) == 0 ? UInt64(max(0, info.st_size)) : 0
        progress?("archive", outputSize, outputSize)
        return ArchiveCreationResult(added: paths.map { String($0.dropFirst(2)) }, skippedSymlinks: [], created: created)
    }

    private static func commonDirectory(of urls: [URL]) -> URL {
        let components = urls.map { $0.deletingLastPathComponent().standardizedFileURL.pathComponents }
        var shared = components[0]
        for candidate in components.dropFirst() {
            var length = 0
            while length < shared.count, length < candidate.count, shared[length] == candidate[length] {
                length += 1
            }
            shared = Array(shared.prefix(length))
        }
        return URL(fileURLWithPath: NSString.path(withComponents: shared), isDirectory: true)
    }
}
public enum BsdtarCapabilityProbe {
    private static let writable = probeWritableFormats()

    public static var writableFormats: Set<ArchiveFormat> { writable }

    private static func probeWritableFormats() -> Set<ArchiveFormat> {
        var formats: Set<ArchiveFormat> = [.zip, .tar]
        let candidates: [ArchiveFormat] = [.tarGzip, .tarXZ, .tarBzip2, .sevenZip]
        for format in candidates {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("wscommander-archive-probe-\(UUID().uuidString)", isDirectory: true)
            do {
                let folder = try StagedEntry.createFolder(at: root)
                defer { _ = folder.remove() }
                let source = root.appendingPathComponent("probe.txt")
                let probe = try folder.createFile(at: source).descriptor
                let text = Array("archive capability probe".utf8)
                let written = write(probe, text, text.count)
                _ = close(probe)
                guard written == text.count else { continue }
                let output = root.appendingPathComponent("probe.\(format.filenameExtension)")
                _ = try folder.recording {
                    try BsdtarArchiveWriter.create(
                        from: [source],
                        at: output,
                        options: ArchivePackOptions(format: format),
                        progress: nil
                    )
                }
                guard try ArchiveFormat.detect(at: output) == format else { continue }
                formats.insert(format)
            } catch {
                continue
            }
        }
        return formats
    }
}
