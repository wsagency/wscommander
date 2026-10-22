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
        case .unsupportedPasswordDelivery(let name): String(localized: "The archiver \(name) requires password delivery that Wscommander does not support.", comment: "Password mode not supported for external archiver.")
        case .timedOut: String(localized: "The external archiver exceeded its progress-reset time limit.", comment: "Archive operation timed out after making no progress.")
        }
    }
    private static func installationHint(for tool: String) -> String {
        switch tool.lowercased() {
        case "unar", "lsar": "The Unarchiver CLI (`brew install unar`)"
        case "unrar": "unrar (`brew install unrar`)"
        case "7z", "7zz": "7-Zip (`brew install 7zip`)"
        default: "\(tool) from its official distribution"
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
        let selected = paths.map { Array(Set($0.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 })).sorted() }
        guard entries.allSatisfy({ Self.safeRelativePath($0.path) && !$0.isSymlink }),
              (selected ?? []).allSatisfy(Self.safeRelativePath) else {
            throw ExternalArchiveError.unsafePath(entries.first(where: { !Self.safeRelativePath($0.path) || $0.isSymlink })?.path ?? "selected path")
        }
        let template = selected == nil ? definition.templates.extractAll : (definition.templates.extractEntries ?? definition.templates.extractAll)
        let entriesToExtract = entries.filter { entry in
            guard let selected else { return true }
            return selected.contains { $0 == entry.path || entry.path.hasPrefix($0 + "/") }
        }
        if let encrypted = entriesToExtract.first(where: \.isEncrypted) {
            if definition.password != nil {
                throw ExternalArchiveError.unsupportedPasswordDelivery(definition.displayName)
            }
            throw ArchiveError.encrypted(encrypted.path)
        }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("wscommander-external-extract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: staging) }
        let arguments = try Self.expand(template, archive: archiveURL, destination: staging, entries: selected ?? [], password: nil)
        let result = try ProcessGroupRunner.runCaptured(executable: executablePath, arguments: arguments,
                                                        workingDirectory: staging, progressResetTimeout: 300,
                                                        outputLimit: 4 * 1024 * 1024, errorLimit: 64 * 1024)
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
        for item in extracted where FileManager.default.fileExists(atPath: item.path) {
            try Self.moveExtractedItem(item, from: staging, to: destination, conflict: conflict, moved: &moved)
        }
        return ArchiveExtractionResult(extracted: moved, skipped: [])
    }
    func rewrite(archiveURL: URL, format _: ArchiveFormat?, at stagedURL: URL, plan: ArchiveMutationPlan,
                 progress: (@Sendable (String, UInt64, UInt64) -> Void)?) throws -> ArchiveCreationResult {
        guard let addTemplate = definition.templates.add, let deleteTemplate = definition.templates.delete else {
            throw ExternalArchiveError.readOnly(definition.displayName)
        }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("wscommander-archive-mutation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: work) }
        try FileManager.default.copyItem(at: archiveURL, to: stagedURL)
        let input = work.appendingPathComponent("input", isDirectory: true)
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: false)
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
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            additions.append(directory)
        }
        for addition in plan.additions {
            let target = try ArchiveMutationPaths.localURL(root: input, relativePath: addition.path, createParents: true)
            try Self.copyAddition(addition.source, to: target, includeSubdirectories: addition.includeSubdirectories)
            additions.append(addition.path)
            for excluded in addition.excludedPaths {
                let excludedURL = try ArchiveMutationPaths.localURL(root: input, relativePath: excluded, createParents: false)
                if FileManager.default.fileExists(atPath: excludedURL.path) { try FileManager.default.removeItem(at: excludedURL) }
                additions.removeAll { $0 == excluded || $0.hasPrefix(excluded + "/") }
            }
        }
        guard additions.allSatisfy(Self.safeRelativePath), removals.allSatisfy(Self.safeRelativePath) else {
            throw ExternalArchiveError.unsafePath("archive mutation path")
        }
        if !removals.isEmpty { try Self.run(add: false, template: deleteTemplate, executablePath: executablePath, archive: stagedURL, input: input, entries: Array(removals)) }
        if !additions.isEmpty { try Self.run(add: true, template: addTemplate, executablePath: executablePath, archive: stagedURL, input: input, entries: additions) }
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

    private static func copyAddition(_ source: URL, to target: URL, includeSubdirectories: Bool) throws {
        var metadata = stat()
        guard lstat(source.path, &metadata) == 0, (metadata.st_mode & S_IFMT) != S_IFLNK else {
            throw TarArchiveError.unsupportedEntry(source.path)
        }
        if (metadata.st_mode & S_IFMT) == S_IFDIR, !includeSubdirectories {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            for child in try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                var childMetadata = stat()
                guard lstat(child.path, &childMetadata) == 0, (childMetadata.st_mode & S_IFMT) != S_IFLNK,
                      (childMetadata.st_mode & S_IFMT) != S_IFDIR else { continue }
                try FileManager.default.copyItem(at: child, to: target.appendingPathComponent(child.lastPathComponent))
            }
        } else {
            try FileManager.default.copyItem(at: source, to: target)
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
            return try array.map { item in
                guard let name = item["XADFileName"] as? String ?? item["name"] as? String else {
                    throw ArchiveError.invalidArchive("external archiver JSON entry did not contain a name")
                }
                let directory = (item["XADIsDirectory"] as? Bool) ?? (item["isDirectory"] as? Bool) ?? name.hasSuffix("/")
                let size = (item["XADFileSize"] as? NSNumber)?.uint64Value ?? (item["size"] as? NSNumber)?.uint64Value ?? 0
                let symlink = (item["XADIsSymbolicLink"] as? Bool) ?? ((item["XADFileType"] as? String)?.localizedCaseInsensitiveContains("symbolic link") ?? false)
                let encrypted = (item["XADIsEncrypted"] as? Bool) ?? (item["isEncrypted"] as? Bool) ?? false
                return ExternalArchiveEntry(path: name, size: size, modificationDate: nil, isDirectory: directory,
                                            isSymlink: symlink, isEncrypted: encrypted)
            }
        case .regex:
            guard let pattern = definition.listParser.pattern else { throw ExternalArchiveError.invalidDefinition(definition.id, "regex pattern is missing") }
            let regex = try NSRegularExpression(pattern: pattern)
            let text = String(decoding: result.standardOutput, as: UTF8.self)
            return text.components(separatedBy: .newlines).compactMap { line in
                guard !definition.listParser.skipMarkers.contains(where: line.contains) else { return nil }
                let range = NSRange(line.startIndex..., in: line)
                guard let match = regex.firstMatch(in: line, range: range), let nameRange = Range(match.range(withName: "name"), in: line) else { return nil }
                let name = String(line[nameRange])
                let size = Range(match.range(withName: "size"), in: line).flatMap { UInt64(line[$0]) } ?? 0
                let dir = Range(match.range(withName: "isDirectory"), in: line).map { ["true", "dir", "directory"].contains(line[$0].lowercased()) } ?? name.hasSuffix("/")
                let date = Range(match.range(withName: "date"), in: line).flatMap { dateRange -> Date? in
                    guard let format = definition.listParser.dateFormat else { return nil }
                    let formatter = DateFormatter()
                    formatter.locale = Locale(identifier: "en_US_POSIX")
                    formatter.dateFormat = format
                    return formatter.date(from: String(line[dateRange]))
                }
                return ExternalArchiveEntry(path: name, size: size, modificationDate: date, isDirectory: dir)
            }
        }
    }

    private static func expand(_ template: [String], archive: URL, destination: URL?, entries: [String],
                               password: String?, sourceDirectory: URL? = nil) throws -> [String] {
        var result: [String] = []
        for part in template {
            if part == "{entries}" { result.append(contentsOf: entries); continue }
            var value = part.replacingOccurrences(of: "{archive}", with: archive.path)
            if let destination { value = value.replacingOccurrences(of: "{destination}", with: destination.path) }
            if let sourceDirectory { value = value.replacingOccurrences(of: "{sourceDirectory}", with: sourceDirectory.path) }
            if value.contains("{password}") {
                guard let password else { throw ExternalArchiveError.unsupportedPasswordDelivery("external archiver") }
                value = value.replacingOccurrences(of: "{password}", with: password)
            }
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
                                          conflict: ArchiveConflictPolicy, moved: inout [String]) throws {
        let relative = item.path.replacingOccurrences(of: staging.path + "/", with: "")
        try validateExtractedTree(item, relativePath: relative)
        let target = destination.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: target.path) {
            switch conflict {
            case .fail: throw ArchiveError.conflict(target.path)
            case .skip: return
            case .replace: try FileManager.default.removeItem(at: target)
            }
        }
        try FileManager.default.moveItem(at: item, to: target)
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
