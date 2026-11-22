import Darwin
import Foundation

/// A button's route file as it was when the copy was submitted. The helper validates
/// its full schema and checks both mounts before transferring any file contents.
public struct DirectCopyRoute: Sendable {
    private struct Mounts: Decodable {
        let sourceMount: String
        let destinationMount: String
    }
    private struct Document: Decodable {
        let schemaVersion: Version
        let sshAlias: String
        let sourceShare: String
        let destinationShare: String
        let sourceMacFolder: String
        let sourceMacDestinationMount: String
        let sourceMacDestinationShare: String
    }

    private struct Version: Decodable {
        let isSupported: Bool

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            isSupported = (try? value.decode(Int.self)) == 1 || (try? value.decode(String.self)) == "1"
        }
    }

    fileprivate let contents: Data

    public init(path: String) throws {
        guard let contents = try? Self.read(path),
              let mounts = try? JSONDecoder().decode(Mounts.self, from: contents),
              Self.isValid(contents, mounts: mounts) else { throw DirectCopyError.invalidRoute(path) }
        self.init(contents: contents)
    }

    private init(contents: Data) { self.contents = contents }

    private static func read(_ path: String) throws -> Data {
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/"), !expanded.utf8.contains(0) else { throw DirectCopyError.routeFile }
        let descriptor = open(expanded, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw DirectCopyError.routeFile }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        let limit = 16 * 1024
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit,
              let bytes = try file.read(upToCount: limit + 1), bytes.count <= limit else {
            throw DirectCopyError.routeFile
        }
        return bytes
    }

    /// Finds the first valid configured route that contains both folders. If the configuration
    /// is incomplete, ordinary copying is allowed only when a match can be ruled out.
    public static func resolve(paths: [String], source: URL, destination: TransferDestination) throws -> Self? {
        try resolve(paths: paths, source: source, destination: destination, isSMB: mountedOnSMB)
    }

    static func resolve(paths: [String], source: URL, destination: TransferDestination,
                        isSMB: (URL) -> Bool?) throws -> Self? {
        guard !paths.isEmpty else { return nil }
        let folder: URL = switch destination {
        case .intoDirectory(let url): url
        case .item(let url): url.deletingLastPathComponent()
        }
        let sourcePaths = matchingPaths(source)
        let destinationPaths = matchingPaths(folder)
        var unusablePath: String?
        var invalidMatch: String?
        for path in paths {
            guard let contents = try? read(path),
                  let mounts = try? JSONDecoder().decode(Mounts.self, from: contents) else {
                if unusablePath == nil { unusablePath = path }
                continue
            }
            let matches = validPath(mounts.sourceMount) && validPath(mounts.destinationMount)
                && contains(sourcePaths, in: mounts.sourceMount) && contains(destinationPaths, in: mounts.destinationMount)
            guard isValid(contents, mounts: mounts) else {
                if matches, invalidMatch == nil { invalidMatch = path }
                if unusablePath == nil { unusablePath = path }
                continue
            }
            if matches { return Self(contents: contents) }
        }
        if let invalidMatch { throw DirectCopyError.invalidRoute(invalidMatch) }
        if let unusablePath, isSMB(source) != false, isSMB(folder) != false {
            throw DirectCopyError.invalidRoute(unusablePath)
        }
        return nil
    }

    private static func isValid(_ contents: Data, mounts: Mounts) -> Bool {
        guard let document = try? JSONDecoder().decode(Document.self, from: contents),
              document.schemaVersion.isSupported else { return false }
        let paths = [mounts.sourceMount, mounts.destinationMount, document.sourceMacFolder, document.sourceMacDestinationMount]
        guard paths.allSatisfy(validPath), mounts.sourceMount != mounts.destinationMount,
            document.sshAlias.range(of: #"\A[A-Za-z0-9][A-Za-z0-9_.-]*\z"#, options: .regularExpression) != nil,
            let source = shareIdentity(document.sourceShare), let destination = shareIdentity(document.destinationShare),
            let remoteDestination = shareIdentity(document.sourceMacDestinationShare) else { return false }
        return source != destination && destination.name == remoteDestination.name
    }

    private static func validPath(_ path: String) -> Bool {
        path.hasPrefix("/") && path != "/" && !path.utf8.contains(0)
            && path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && $0 != "." && $0 != ".."
            }
    }

    private static func shareIdentity(_ share: String) -> (host: String, name: String)? {
        guard share.range(of: #"\A//[^/\s@?#]+/[^/\x{0}\r\n]+\z"#, options: .regularExpression) != nil,
              let separator = share.dropFirst(2).firstIndex(of: "/") else { return nil }
        return (share.dropFirst(2)[..<separator].lowercased(), String(share.suffix(from: share.index(after: separator))))
    }

    private static func mountedOnSMB(_ folder: URL) -> Bool? {
        let directory = open(folder.path, O_EXEC | O_DIRECTORY | O_CLOEXEC | O_NONBLOCK)
        guard directory >= 0 else { return nil }
        defer { close(directory) }
        var mount = statfs()
        guard Darwin.fstatfs(directory, &mount) == 0 else { return nil }
        return withUnsafeBytes(of: mount.f_fstypename) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) == "smbfs"
        }
    }

    private static func contains(_ paths: [[String]], in mount: String) -> Bool {
        // Compare path components to keep sibling mounts such as Media and Media-1 distinct.
        // A same-object spelling also selects the route. The helper checks the spelling
        // and mount before copying, and refuses paths that require following symlinks.
        let root = URL(fileURLWithPath: mount, isDirectory: true).standardizedFileURL
        let components = root.pathComponents
        return paths.contains { path in
            if path.starts(with: components) { return true }
            let prefix = path.prefix(components.count)
            guard prefix.map({ $0.lowercased() }) == components.map({ $0.lowercased() }) else { return false }
            let alternate = NSURL.fileURL(withPathComponents: Array(prefix))
            guard let alternate, let expected = StagedEntry.identity(at: root) else { return false }
            return StagedEntry.identity(at: alternate) == expected
        }
    }

    private static func matchingPaths(_ url: URL) -> [[String]] {
        [url.standardizedFileURL.pathComponents, url.resolvingSymlinksInPath().standardizedFileURL.pathComponents]
    }
}

public struct DirectCopyPlan: Sendable {
    let route: DirectCopyRoute
    let sourceFolder: URL
    let helper: URL?

    public init(route: DirectCopyRoute, sourceFolder: URL, helper: URL?) {
        self.route = route
        self.sourceFolder = sourceFolder
        self.helper = helper
    }

    func perform(_ operation: PaneOperation, beforeItem: PaneFileOperations.TransferCheckpoint?,
                 progress: @escaping @Sendable (FileOperationProgress) -> Void) async -> PaneOperationReport {
        var items: [PaneOperationItemResult] = []
        var output: PaneEntryReference?
        var failureIndex = 0
        do {
            try Task.checkCancellation()
            guard case .local(let destination) = operation.destination, operation.name == nil else {
                throw DirectCopyError.namedTarget
            }
            guard let helper else { throw DirectCopyError.helperMissing }
            let local = LocalFileOperations()
            let destinationVersion = try local.directoryVersion(at: destination)
            var sources: [(URL, LocalFileOperations.EntryAndParent)] = []
            for (index, reference) in operation.sources.enumerated() {
                failureIndex = index
                guard case .local(let source) = reference,
                      source.deletingLastPathComponent().path.utf8.elementsEqual(sourceFolder.path.utf8) else {
                    throw DirectCopyError.selection
                }
                sources.append((source, try local.entryAndParent(at: source)))
            }

            failureIndex = 0
            let scratch = try TemporaryDirectory()
            defer { try? FileManager.default.removeItem(at: scratch.url) }
            let routeFile = scratch.url.appendingPathComponent("route.json")
            try route.contents.write(to: routeFile)
            let cleanPerl = ["PERL5OPT", "PERL5LIB", "PERLLIB", "PERL_UNICODE", "PERLIO"].flatMap { ["-u", $0] }
            let verification = operation.settings.verifyCopiesWithChecksum ? ["--verify-sha256"] : []
            let arguments = cleanPerl + ["/usr/bin/perl", helper.path] + verification
                + [routeFile.path, sourceFolder.path, destination.path]
            let totalItems = sources.count
            var bytesCopied: Int64 = 0
            for (index, item) in sources.enumerated() {
                failureIndex = index
                let (source, expected) = item
                output = nil
                try Task.checkCancellation()
                _ = try await beforeItem?()
                try Task.checkCancellation()
                try OperationAuthority.current?.requireFileChanges()
                guard let currentDestination = try? local.directoryVersion(at: destination),
                      destinationVersion.matchesIdentity(currentDestination) else {
                    throw DirectCopyError.changedDestination(destination.path)
                }
                guard let current = try? local.entryAndParent(at: source), expected.parent == current.parent,
                      expected.version.matchesIdentity(current.version) else {
                    throw DirectCopyError.changedSource(source.path)
                }
                let target = destination.appendingPathComponent(source.lastPathComponent)
                let previousBytes = bytesCopied
                let counters = DirectCopyCounters { written, total in
                    progress(FileOperationProgress(completedItems: index, totalItems: totalItems,
                        currentPath: target.path, bytesCopied: FileOperationProgress.addingBytes(previousBytes, written),
                        totalBytes: totalItems == 1 ? total : nil))
                }
                progress(FileOperationProgress(completedItems: index, totalItems: totalItems,
                                               currentPath: target.path, bytesCopied: bytesCopied))
                output = .local(target)
                let result = try await CommandLineInterpreter.executeProgram(executable: "/usr/bin/env",
                    arguments: arguments + [source.path], workingDirectory: scratch.url, outputLimit: 16 * 1024,
                    streamFullStandardOutput: true, onStandardOutput: { counters.receive($0) })
                guard result.exitStatus == 0 else {
                    let diagnostic = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
                    throw DirectCopyError.workerFailure(target.path, diagnostic)
                }
                let count = counters.latest
                bytesCopied = FileOperationProgress.addingBytes(bytesCopied, count.written)
                items.append(.init(source: operation.sources[index], destination: output, outcome: .completed))
                progress(FileOperationProgress(completedItems: index + 1, totalItems: totalItems,
                    currentPath: target.path, bytesCopied: bytesCopied, totalBytes: totalItems == 1 ? count.total : nil))
            }
        } catch is CancellationError {
            for (offset, source) in operation.sources.dropFirst(items.count).enumerated() {
                items.append(.init(source: source, destination: offset == 0 ? output : nil, outcome: .cancelled))
            }
            return PaneOperationReport(items: items, wasCancelled: true)
        } catch {
            let unattempted = String(localized: "Direct Copy stopped before this item was attempted.", bundle: .main)
            if operation.sources.isEmpty {
                items.append(.init(source: nil, destination: nil, outcome: .failed(error.localizedDescription)))
            }
            items += operation.sources.enumerated().dropFirst(items.count).map { index, source in
                if index == failureIndex {
                    return .init(source: source, destination: output, outcome: .failed(error.localizedDescription))
                }
                return .init(source: source, destination: nil, outcome: .failed(unattempted))
            }
        }
        return PaneOperationReport(items: items, wasCancelled: false)
    }

    private struct TemporaryDirectory {
        let url: URL

        init() throws {
            let template = FileManager.default.temporaryDirectory.appendingPathComponent("wscommander-direct.XXXXXX")
            var bytes = Array(template.path.utf8CString)
            guard let path = bytes.withUnsafeMutableBufferPointer({ buffer in
                mkdtemp(buffer.baseAddress!).map { String(cString: $0) }
            }) else { throw DirectCopyError.routeFile }
            url = URL(fileURLWithPath: path, isDirectory: true)
        }
    }
}

/// A checked record reports logical bytes written. Neither it nor the helper's
/// human-readable messages mark a selected item complete.
final class DirectCopyCounters: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()
    private var discardingLine = false
    private var written: Int64 = 0
    private var total: Int64?
    private let update: @Sendable (Int64, Int64) -> Void

    init(update: @escaping @Sendable (Int64, Int64) -> Void) { self.update = update }

    var latest: (written: Int64, total: Int64?) { lock.withLock { (written, total) } }

    func receive(_ bytes: Data) {
        lock.withLock {
            pending.append(bytes)
            while let newline = pending.firstIndex(of: 0x0A) {
                if !discardingLine, newline - pending.startIndex <= 128 {
                    let fields = pending[..<newline].split(separator: 0x20, omittingEmptySubsequences: false)
                    if fields.count == 3, fields[0].elementsEqual("WSC-DIRECT-PROGRESS".utf8),
                       let next = Self.decimal(fields[1]), let size = Self.decimal(fields[2]),
                       (total == nil || total == size), next >= written, next <= size {
                        written = next
                        total = size
                        update(next, size)
                    }
                }
                pending.removeSubrange(...newline)
                discardingLine = false
            }
            if pending.count > 128 {
                pending.removeAll(keepingCapacity: true)
                discardingLine = true
            }
        }
    }

    private static func decimal(_ bytes: Data.SubSequence) -> Int64? {
        guard !bytes.isEmpty, bytes.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
        return Int64(String(decoding: bytes, as: UTF8.self))
    }
}

enum DirectCopyError: LocalizedError {
    case routeFile, invalidRoute(String), helperMissing, namedTarget, selection, changedDestination(String), changedSource(String), workerFailure(String, String)

    var errorDescription: String? {
        switch self {
        case .routeFile: String(localized: "Could not read or prepare the Direct Copy route file.", bundle: .main)
        case .invalidRoute(let path): String(localized: "Could not use the configured Direct Copy route at \(path).", bundle: .main)
        case .helperMissing: String(localized: "The bundled Direct Copy helper is missing.", bundle: .main)
        case .namedTarget: String(localized: "Direct Copy keeps the original name. Choose a destination folder to use this route.", bundle: .main)
        case .selection: String(localized: "Direct Copy requires selected items directly inside the source pane folder.", bundle: .main)
        case .changedDestination(let path): String(localized: "The destination folder changed during the transfer: \(path)", bundle: .main, comment: "Transfer error when the selected destination path leads to a different folder.")
        case .changedSource(let path): String(localized: "The selected Direct Copy source changed: \(path)", bundle: .main)
        case .workerFailure(let path, let diagnostic):
            [String(localized: "Direct Copy failed at \(path).", bundle: .main), diagnostic].filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }
}
