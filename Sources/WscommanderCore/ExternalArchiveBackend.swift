import Foundation

public struct ExternalArchiveEntry: Sendable, Equatable {
    public let path: String
    public let size: UInt64
    public let modificationDate: Date?
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let isEncrypted: Bool
    public init(path: String, size: UInt64, modificationDate: Date?, isDirectory: Bool,
                isSymlink: Bool = false, isEncrypted: Bool = false) {
        self.path = path; self.size = size; self.modificationDate = modificationDate
        self.isDirectory = isDirectory; self.isSymlink = isSymlink; self.isEncrypted = isEncrypted
    }
}

public enum ExternalArchiveError: Error, LocalizedError, Sendable {
    case unavailable(String)
    case invalidDefinition(String, String)
    case readOnly(String)
    case processFailed(String)
    case outputTooLarge
    case unsafePath(String)
    case missingExtractedEntry(String)
    case unsupportedPasswordDelivery(String)
    case timedOut

    public var errorDescription: String? {
        switch self {
        case .unavailable(let tool): String(localized: "No installed archiver can read this archive. Install \(Self.installationHint(for: tool)) and try again.", comment: "Actionable error when no external archiver is installed.")
        case .invalidDefinition(let id, let reason): String(localized: "Archiver definition \(id) is invalid: \(reason)", comment: "External archiver definition validation error.")
        case .readOnly(let name): String(localized: "\(name) is read-only because its definition does not provide both add and delete commands.", comment: "Mutation rejected for a read-only external archive.")
        case .processFailed(let message): String(localized: "External archiver failed: \(message)", comment: "External archiver process failure with captured diagnostic.")
        case .outputTooLarge: String(localized: "External archiver output exceeded the safety limit.", comment: "External archiver output exceeded its bounded capture limit.")
        case .unsafePath(let path): String(localized: "The archiver produced an unsafe path and extraction was stopped: \(path)", comment: "Unsafe path rejected during external archive extraction.")
        case .missingExtractedEntry(let path): String(localized: "The external archiver did not extract the requested entry: \(path)", comment: "Requested archive entry was absent from the extraction staging directory.")
        case .unsupportedPasswordDelivery(let name): String(localized: "The archiver \(name) requires password delivery that WS Commander does not support.", comment: "Password mode not supported for external archiver.")
        case .timedOut: String(localized: "The external archiver exceeded its progress-reset time limit.", comment: "Archive operation timed out after making no progress.")
        }
    }
    private static func installationHint(for tool: String) -> String {
        switch tool.lowercased() {
        case "unar", "lsar": "The Unarchiver CLI (`brew install unar`)"
        case "unrar": "unrar (`brew install unrar`)"
        case "7z", "7zz": "7-Zip (`brew install 7zip`)"
        default: String(localized: "\(tool) from its official distribution", bundle: .main, comment: "Installation hint for an external archiver tool.")
        }
    }
}

struct ExternalArchiveBackend: ArchiveBackend {
    let archiveURL: URL
    let definition: ExternalArchiverDefinition
    let executablePath: String
    let externalEntries: [ExternalArchiveEntry]
    var isWritable: Bool { definition.isWritable }
    var entries: [ArchiveBackendEntry] { externalEntries.map { .init(path: $0.path, size: $0.size, modificationDate: $0.modificationDate, isDirectory: $0.isDirectory, isSymlink: $0.isSymlink, isEncrypted: $0.isEncrypted) } }

    init(archiveURL: URL, definition: ExternalArchiverDefinition, executablePath: String? = nil) throws {
        guard let executablePath = executablePath ?? ExternalArchiverExecutable.resolve(definition.executable) else {
            throw ExternalArchiveError.unavailable(definition.executable)
        }
        self.archiveURL = archiveURL; self.definition = definition; self.executablePath = executablePath
        guard let reason = definition.validationError() else { self.externalEntries = try Self.list(archiveURL, definition, executablePath); return }
        throw ExternalArchiveError.invalidDefinition(definition.id, reason)
    }

    func children(of path: String) -> [ArchiveBackendEntry] {
        let prefix = path.isEmpty ? "" : path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/"
        var children: [String: ArchiveBackendEntry] = [:]
        for item in entries where item.path.hasPrefix(prefix) {
            let remainder = String(item.path.dropFirst(prefix.count))
            guard !remainder.isEmpty else { continue }
            let name = remainder.split(separator: "/", maxSplits: 1).first.map(String.init) ?? remainder
            let childPath = prefix + name
            if remainder == name || remainder == name + "/" { children[name] = item }
            else if children[name] == nil { children[name] = .init(path: childPath + "/", size: 0, modificationDate: nil, isDirectory: true, isSymlink: false) }
        }
        return children.values.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func extract(paths: [String]?, to destination: URL, conflict: ArchiveConflictPolicy,
                 progress: (@Sendable (String, UInt64, UInt64) -> Void)?) throws -> ArchiveExtractionResult {
        try extract(paths: paths, to: destination, conflict: conflict, progress: progress, fileManager: .default)
    }

    func extract(paths: [String]?, to destination: URL, conflict: ArchiveConflictPolicy,
                 progress: (@Sendable (String, UInt64, UInt64) -> Void)?,
                 fileManager: FileManager) throws -> ArchiveExtractionResult {
        // The archiver writes by path: an automation API operation does not start it.
        try PathWritingTool.requireUserOperation(to: .extract, archiveURL)
        let selected = paths.map { Array(Set($0.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 })).sorted() }
        guard (selected ?? []).allSatisfy(Self.safeRelativePath) else {
            throw ExternalArchiveError.unsafePath("selected path")
        }
        let template = selected == nil ? definition.templates.extractAll : (definition.templates.extractEntries ?? definition.templates.extractAll)
        let hasSelectedExtractionTemplate = selected != nil && definition.templates.extractEntries != nil
        let entriesToExtract = entries.filter { entry in
            guard hasSelectedExtractionTemplate, let selected else { return true }
            return selected.contains { $0 == entry.path || entry.path.hasPrefix($0 + "/") }
        }
        guard entriesToExtract.allSatisfy({ Self.safeRelativePath($0.path) && !$0.isSymlink }) else {
            throw ExternalArchiveError.unsafePath(entriesToExtract.first(where: { !Self.safeRelativePath($0.path) || $0.isSymlink })?.path ?? "selected path")
        }
        if let encrypted = entriesToExtract.first(where: \.isEncrypted) {
            if definition.password != nil {
                throw ExternalArchiveError.unsupportedPasswordDelivery(definition.displayName)
            }
            throw ArchiveError.encrypted(encrypted.path)
        }
        // The tool extracts into a folder made for it. What it leaves there is handed over
        // entry by entry, and the folder is removed with what was recorded in it; a folder
        // that stays fails the extraction, and the error names it.
        let stagingFolder = try StagedEntry.createFolder(at: FileManager.default.temporaryDirectory
            .appendingPathComponent("wscommander-external-extract-\(UUID().uuidString)", isDirectory: true))
        let extraction: ArchiveExtractionResult
        do {
            extraction = try extract(template, selected: selected, listed: entriesToExtract, in: stagingFolder, to: destination,
                                     conflict: conflict, fileManager: fileManager)
        } catch {
            throw LocalFileOperations.discardingFolder(stagingFolder, after: error) ?? error
        }
        if let kept = LocalFileOperations.discardingFolder(stagingFolder, after: nil) { throw kept }
        return extraction
    }

    private func extract(_ template: [String], selected: [String]?, listed: [ArchiveBackendEntry], in stagingFolder: StagedEntry.Folder,
                         to destination: URL, conflict: ArchiveConflictPolicy, fileManager: FileManager) throws -> ArchiveExtractionResult {
        let staging = stagingFolder.url
        let arguments = try Self.expand(template, archive: archiveURL, destination: staging, entries: selected ?? [], password: nil)
        // The tool writes by path. When it has exited, also after a failure, what it was asked
        // to make is recorded: an entry with a path and a kind the archive lists. (The sizes a
        // definition's listing gives are not relied on.) Anything else in the folder by then
        // is not the extraction's.
        let expected = listed.map { StagedEntry.Expected(path: $0.path, kind: $0.isDirectory ? .folder : .file) }
        let result: ProcessGroupRunnerResult
        do {
            result = try ProcessGroupRunner.runCaptured(executable: executablePath, arguments: arguments,
                                                        workingDirectory: staging, progressResetTimeout: 300,
                                                        outputLimit: 4 * 1024 * 1024, errorLimit: 64 * 1024)
        } catch {
            stagingFolder.adopt(expected)
            throw error
        }
        stagingFolder.adopt(expected)
        if result.timedOut { throw ExternalArchiveError.timedOut }
        if result.outputTruncated { throw ExternalArchiveError.outputTooLarge }
        guard result.exitStatus == 0 else {
            let message = String(decoding: result.standardError, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ExternalArchiveError.processFailed(message.isEmpty ? "exit status \(result.exitStatus)" : message)
        }
        let extracted: [URL]
        if let selected {
            let roots = selected.filter { path in !selected.contains { other in path != other && path.hasPrefix(other + "/") } }
            extracted = roots.map { staging.appendingPathComponent($0) }
        } else {
            extracted = try FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [])
        }
        var moved: [String] = []
        for item in extracted {
            guard FileManager.default.fileExists(atPath: item.path) else {
                let relative = String(item.path.dropFirst(staging.path.count + 1))
                throw ExternalArchiveError.missingExtractedEntry(relative)
            }
            // Only what the tool was asked to make is handed over, with everything below it.
            try stagingFolder.requireTree(at: item)
            try Self.moveExtractedItem(item, from: staging, to: destination, conflict: conflict, moved: &moved, fileManager: fileManager)
        }
        // What was moved out is now in the work folder this extraction is for, when there is
        // one: the same entries when they were renamed there. On another volume the move made
        // copies, by path; those are recorded as what was asked for, like a tool's output.
        if let folder = StagedEntry.recording {
            if StagedEntry.identity(at: staging)?.device == StagedEntry.identity(at: destination)?.device {
                folder.contents.record(contentsOf: stagingFolder.contents)
            } else {
                folder.adopt(expected, below: destination)
            }
        }
        return ArchiveExtractionResult(extracted: moved, skipped: [])
    }
    /// The tool changes a copy of the archive by its path, and may replace it there, so the
    /// copy is made in a folder created for it next to `stagedURL`; the finished archive is
    /// moved to `stagedURL`, which must be unused.
    func rewrite(archiveURL: URL, format: ArchiveFormat?, at stagedURL: URL, plan: ArchiveMutationPlan,
                 progress: (@Sendable (String, UInt64, UInt64) -> Void)?) throws -> ArchiveCreationResult {
        guard definition.templates.add != nil, definition.templates.delete != nil else {
            throw ExternalArchiveError.readOnly(definition.displayName)
        }
        // The archiver changes a copy of the archive by its path: an automation API operation does not start it.
        try PathWritingTool.requireUserOperation(to: .change, archiveURL)
        let output = try StagedEntry.Workshop(for: stagedURL)
        var result: ArchiveCreationResult
        do {
            // The folder the additions are laid out in. One that cannot be removed fails the rewrite.
            let work = try StagedEntry.createFolder(at: FileManager.default.temporaryDirectory
                .appendingPathComponent("wscommander-archive-mutation-\(UUID().uuidString)", isDirectory: true))
            do {
                result = try work.recording { try rewrite(archiveURL: archiveURL, in: output, work: work, plan: plan, progress: progress) }
            } catch {
                throw LocalFileOperations.discardingFolder(work, after: error) ?? error
            }
            if let kept = LocalFileOperations.discardingFolder(work, after: nil) { throw kept }
        } catch {
            throw output.abandon(after: error)
        }
        result.created = try output.deliver()
        return result
    }

    /// The copy of the archive that the tool changes is made by this process, in `output`'s
    /// folder, and recorded there. A tool may change that file or put a new one in its place,
    /// so when the tools have exited, the file under the output's name is recorded again: a
    /// file another program put under that name while a tool ran is taken for the tool's.
    private func rewrite(archiveURL: URL, in output: StagedEntry.Workshop, work: StagedEntry.Folder, plan: ArchiveMutationPlan,
                         progress: (@Sendable (String, UInt64, UInt64) -> Void)?) throws -> ArchiveCreationResult {
        guard let addTemplate = definition.templates.add, let deleteTemplate = definition.templates.delete else {
            throw ExternalArchiveError.readOnly(definition.displayName)
        }
        let stagedURL = output.output
        try output.work.copy(archiveURL, to: stagedURL)
        let input = work.url.appendingPathComponent("input", isDirectory: true)
        try StagedEntry.createFolders(to: input, below: work.url)
        var additions: [String] = []
        var removals = plan.removals
        for (oldPath, newPath) in plan.renames {
            guard Self.safeRelativePath(oldPath), Self.safeRelativePath(newPath) else { throw ExternalArchiveError.unsafePath(oldPath) }
            _ = try extract(paths: [oldPath], to: input, conflict: .replace, progress: progress)
            let oldURL = input.appendingPathComponent(oldPath)
            let newURL = try ArchiveMutationPaths.localURL(root: input, relativePath: newPath, createParents: true)
            try FileManager.default.moveItem(at: oldURL, to: newURL)
            removals.insert(oldPath)
            additions.append(newPath)
        }
        for directory in plan.directories {
            let target = try ArchiveMutationPaths.localURL(root: input, relativePath: directory, createParents: true)
            try StagedEntry.createFolders(to: target, below: input)
            additions.append(directory)
        }
        for addition in plan.additions {
            let target = try ArchiveMutationPaths.localURL(root: input, relativePath: addition.path, createParents: true)
            try Self.copyAddition(addition.source, to: target, in: work, includeSubdirectories: addition.includeSubdirectories)
            additions.append(addition.path)
            for excluded in addition.excludedPaths {
                let excludedURL = try ArchiveMutationPaths.localURL(root: input, relativePath: excluded, createParents: false)
                if let leftover = work.removeEntry(at: excludedURL) { throw ExternalArchiveError.processFailed(leftover) }
                additions.removeAll { $0 == excluded || $0.hasPrefix(excluded + "/") }
            }
        }
        guard additions.allSatisfy(Self.safeRelativePath), removals.allSatisfy(Self.safeRelativePath) else {
            throw ExternalArchiveError.unsafePath("archive mutation path")
        }
        // The tool adds what this rewrite laid out, and nothing another program put next to it.
        try work.requireTree(at: input)
        do {
            if !removals.isEmpty { try Self.run(add: false, template: deleteTemplate, executablePath: executablePath, archive: stagedURL, input: input, entries: Array(removals)) }
            if !additions.isEmpty { try Self.run(add: true, template: addTemplate, executablePath: executablePath, archive: stagedURL, input: input, entries: additions) }
        } catch {
            output.adoptOutput()
            throw error
        }
        output.adoptOutput()
        _ = try ExternalArchiveBackend(archiveURL: stagedURL, definition: definition, executablePath: executablePath)
        return ArchiveCreationResult(added: additions, skippedSymlinks: [])
    }

    private static func run(add: Bool, template: [String], executablePath: String, archive: URL,
                            input: URL, entries: [String]) throws {
        let args = try expand(template, archive: archive, destination: nil, entries: entries, password: nil,
                              sourceDirectory: add ? input : nil)
        let result = try ProcessGroupRunner.runCaptured(executable: executablePath, arguments: args,
                                                        workingDirectory: add ? input : nil, progressResetTimeout: 300,
                                                        outputLimit: 4 * 1024 * 1024, errorLimit: 64 * 1024)
        if result.timedOut { throw ExternalArchiveError.timedOut }
        if result.outputTruncated { throw ExternalArchiveError.outputTooLarge }
        guard result.exitStatus == 0 else {
            let message = String(decoding: result.standardError, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ExternalArchiveError.processFailed(message.isEmpty ? "exit status \(result.exitStatus)" : message)
        }
    }

    /// Copies an addition into `work`, the rewrite's folder, which records what is created.
    private static func copyAddition(_ source: URL, to target: URL, in work: StagedEntry.Folder, includeSubdirectories: Bool) throws {
        var metadata = stat()
        guard lstat(source.path, &metadata) == 0, (metadata.st_mode & S_IFMT) != S_IFLNK else {
            throw TarArchiveError.unsupportedEntry(source.path)
        }
        if (metadata.st_mode & S_IFMT) == S_IFDIR, !includeSubdirectories {
            try work.createFolders(to: target)
            for child in try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                var childMetadata = stat()
                guard lstat(child.path, &childMetadata) == 0, (childMetadata.st_mode & S_IFMT) != S_IFLNK,
                      (childMetadata.st_mode & S_IFMT) != S_IFDIR else { continue }
                try work.copy(child, to: target.appendingPathComponent(child.lastPathComponent))
            }
        } else {
            try work.copy(source, to: target)
        }
        try validateExtractedTree(target, relativePath: target.lastPathComponent)
    }

    private static func list(_ archive: URL, _ definition: ExternalArchiverDefinition, _ executable: String) throws -> [ExternalArchiveEntry] {
        let args = try expand(definition.templates.list, archive: archive, destination: nil, entries: [], password: nil)
        let listExecutable: String
        if let name = definition.templates.listExecutable {
            guard let resolved = ExternalArchiverExecutable.resolve(name) else { throw ExternalArchiveError.unavailable(name) }
            listExecutable = resolved
        } else { listExecutable = executable }
        let result = try ProcessGroupRunner.runCaptured(executable: listExecutable, arguments: args,
                                                        progressResetTimeout: 60,
                                                        outputLimit: 16 * 1024 * 1024, errorLimit: 64 * 1024)
        if result.timedOut { throw ExternalArchiveError.timedOut }
        if result.outputTruncated { throw ExternalArchiveError.outputTooLarge }
        guard result.exitStatus == 0 else {
            let message = String(decoding: result.standardError, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ExternalArchiveError.processFailed(message.isEmpty ? "exit status \(result.exitStatus)" : message)
        }
        switch definition.listParser.kind {
        case .lsarJSON:
            let root = try JSONSerialization.jsonObject(with: result.standardOutput)
            let dict = root as? [String: Any]
            guard let array = dict?["lsarContents"] as? [[String: Any]] ?? dict?["contents"] as? [[String: Any]] else {
                throw ArchiveError.invalidArchive("external archiver JSON did not contain a contents array")
            }
            let formatter = Self.dateFormatter("yyyy-MM-dd HH:mm:ss Z")
            return try array.map { item in
                guard let name = item["XADFileName"] as? String ?? item["name"] as? String else {
                    throw ArchiveError.invalidArchive("external archiver JSON entry did not contain a name")
                }
                let directory = (item["XADIsDirectory"] as? Bool) ?? (item["isDirectory"] as? Bool) ?? name.hasSuffix("/")
                let size = (item["XADFileSize"] as? NSNumber)?.uint64Value ?? (item["size"] as? NSNumber)?.uint64Value ?? 0
                let symlink = (item["XADIsSymbolicLink"] as? Bool) ?? ((item["XADFileType"] as? String)?.localizedCaseInsensitiveContains("symbolic link") ?? false)
                let encrypted = (item["XADIsEncrypted"] as? Bool) ?? (item["isEncrypted"] as? Bool) ?? false
                let date = (item["XADLastModificationDate"] as? String).flatMap(formatter.date(from:))
                return ExternalArchiveEntry(path: name, size: size, modificationDate: date, isDirectory: directory,
                                            isSymlink: symlink, isEncrypted: encrypted)
            }
        case .regex:
            guard let pattern = definition.listParser.pattern else { throw ExternalArchiveError.invalidDefinition(definition.id, "regex pattern is missing") }
            let regex = try NSRegularExpression(pattern: pattern)
            let text = String(decoding: result.standardOutput, as: UTF8.self)
            let formatter = definition.listParser.dateFormat.map(Self.dateFormatter)
            return text.components(separatedBy: .newlines).compactMap { line in
                guard !definition.listParser.skipMarkers.contains(where: line.contains) else { return nil }
                let range = NSRange(line.startIndex..., in: line)
                guard let match = regex.firstMatch(in: line, range: range), let nameRange = Range(match.range(withName: "name"), in: line) else { return nil }
                let name = String(line[nameRange])
                let size = Range(match.range(withName: "size"), in: line).flatMap { UInt64(line[$0]) } ?? 0
                let dir = Range(match.range(withName: "isDirectory"), in: line).map { ["true", "dir", "directory"].contains(line[$0].lowercased()) } ?? name.hasSuffix("/")
                let date = Range(match.range(withName: "date"), in: line).flatMap { formatter?.date(from: String(line[$0])) }
                return ExternalArchiveEntry(path: name, size: size, modificationDate: date, isDirectory: dir)
            }
        case .unrarTechnical:
            return Self.parseTechnicalBlocks(String(decoding: result.standardOutput, as: UTF8.self), separator: "Name:", kind: .unrarTechnical)
        case .sevenZipTechnical:
            let text = String(decoding: result.standardOutput, as: UTF8.self)
            guard let separator = text.range(of: "----------") else { return [] }
            return Self.parseTechnicalBlocks(String(text[separator.upperBound...]), separator: "Path =", kind: .sevenZipTechnical)
        }
    }

    private static func dateFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = format
        return formatter
    }

    private static func parseTechnicalBlocks(_ text: String, separator: String,
                                             kind: ExternalArchiverDefinition.ListParser.Kind) -> [ExternalArchiveEntry] {
        let formatters = ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm:ss Z"].map(dateFormatter)
        var records: [[String: String]] = []
        var record: [String: String] = [:]
        for line in text.components(separatedBy: .newlines) {
            if line.isEmpty {
                if !record.isEmpty { records.append(record); record = [:] }
                continue
            }
            let delimiter = kind == .unrarTechnical ? ":" : "="
            guard let range = line.range(of: delimiter) else { continue }
            let key = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let value = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if key == separator { record["Name"] = value } else { record[key] = value }
        }
        if !record.isEmpty { records.append(record) }
        return records.compactMap { fields in
            guard let name = fields["Name"] ?? fields["Path"], !name.isEmpty else { return nil }
            let directory: Bool
            let symlink: Bool
            if kind == .unrarTechnical {
                let type = fields["Type"] ?? ""
                directory = type.caseInsensitiveCompare("Directory") == .orderedSame
                let attributes = fields["Attributes"] ?? ""
                symlink = type.localizedCaseInsensitiveContains("symlink") || type.localizedCaseInsensitiveContains("symbolic") || attributes.hasPrefix("L")
            } else {
                let attributes = fields["Attributes"] ?? ""
                directory = fields["Folder"] == "+" || attributes.hasPrefix("D")
                symlink = attributes.localizedCaseInsensitiveContains("L") && !directory
            }
            let size = UInt64(fields["Size"] ?? "") ?? 0
            let dateText = fields["mtime"] ?? fields["Modified"] ?? ""
            let date = formatters.lazy.compactMap { $0.date(from: dateText) }.first
            let flags = fields["Flags"] ?? ""
            let encrypted = fields["Encrypted"] == "+" || fields["Encrypted"]?.lowercased() == "true" || flags.localizedCaseInsensitiveContains("encrypted")
            return ExternalArchiveEntry(path: name, size: size, modificationDate: date, isDirectory: directory,
                                        isSymlink: symlink, isEncrypted: encrypted)
        }
    }

    private static func expand(_ template: [String], archive: URL, destination: URL?, entries: [String],
                               password: String?, sourceDirectory: URL? = nil) throws -> [String] {
        var result: [String] = []
        let values: [String: String] = [
            "archive": archive.path,
            "destination": destination?.path ?? "",
            "sourceDirectory": sourceDirectory?.path ?? "",
            "password": password ?? ""
        ]
        let pattern = try NSRegularExpression(pattern: #"\{([A-Za-z]+)\}"#)
        for part in template {
            if part == "{entries}" { result.append(contentsOf: entries); continue }
            let nsPart = part as NSString
            let matches = pattern.matches(in: part, range: NSRange(location: 0, length: nsPart.length))
            var value = ""
            var cursor = 0
            for match in matches {
                value += nsPart.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                let name = nsPart.substring(with: match.range(at: 1))
                guard let replacement = values[name] else {
                    throw ExternalArchiveError.invalidDefinition("external archiver", "template contains an unknown placeholder")
                }
                if name == "password", password == nil {
                    throw ExternalArchiveError.unsupportedPasswordDelivery("external archiver")
                }
                if (name == "destination" && destination == nil) || (name == "sourceDirectory" && sourceDirectory == nil) {
                    throw ExternalArchiveError.invalidDefinition("external archiver", "template requires an unavailable placeholder")
                }
                value += replacement
                cursor = match.range.location + match.range.length
            }
            value += nsPart.substring(from: cursor)
            result.append(value)
        }
        return result
    }

    private static func safeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~"), !path.contains("\\") else { return false }
        let normalized = path.hasSuffix("/") ? String(path.dropLast()) : path
        return !normalized.isEmpty && normalized.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func moveExtractedItem(_ item: URL, from staging: URL, to destination: URL,
                                          conflict: ArchiveConflictPolicy, moved: inout [String],
                                          fileManager: FileManager) throws {
        let relative = item.path.replacingOccurrences(of: staging.path + "/", with: "")
        try validateExtractedTree(item, relativePath: relative)
        let target = destination.appendingPathComponent(relative)
        if fileManager.fileExists(atPath: destination.path) {
            try StagedEntry.createFolders(to: target.deletingLastPathComponent(), below: destination)
        } else {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        if fileManager.fileExists(atPath: target.path) {
            switch conflict {
            case .fail: throw ArchiveError.conflict(target.path)
            case .skip: return
            case .replace:
                let backup = target.deletingLastPathComponent()
                    .appendingPathComponent(".wscommander-backup-\(UUID().uuidString)")
                // What is set aside; only that entry is put back or removed afterwards.
                let displaced = StagedEntry.identity(at: target)
                try fileManager.moveItem(at: target, to: backup)
                // With what is in it when it has been moved aside, if it is a folder.
                let displacedContents = StagedEntry.Manifest()
                if StagedEntry.identity(at: backup) == displaced { StagedEntry.recordTree(at: backup, into: displacedContents) }
                do {
                    try fileManager.moveItem(at: item, to: target)
                } catch {
                    let moveError = error
                    guard displaced != nil, StagedEntry.identity(at: backup) == displaced else {
                        throw ExternalArchiveError.processFailed("\(moveError.localizedDescription) \(StagedEntry.kept(at: backup.path))")
                    }
                    // `moveItem` replaces nothing.
                    try fileManager.moveItem(at: backup, to: target)
                    throw moveError
                }
                _ = StagedEntry.remove(backup, created: displaced, contents: displacedContents)
                moved.append(relative)
                return
            }
        }
        try fileManager.moveItem(at: item, to: target)
        moved.append(relative)
    }

    private static func validateExtractedTree(_ item: URL, relativePath: String) throws {
        guard safeRelativePath(relativePath) else { throw ExternalArchiveError.unsafePath(relativePath) }
        let values = try item.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values.isSymbolicLink != true else { throw ExternalArchiveError.unsafePath(relativePath) }
        if values.isDirectory == true {
            let children = try FileManager.default.contentsOfDirectory(at: item, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey], options: [])
            for child in children {
                try validateExtractedTree(child, relativePath: relativePath + "/" + child.lastPathComponent)
            }
        }
    }
}
