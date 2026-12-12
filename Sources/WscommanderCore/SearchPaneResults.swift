import Darwin
import Foundation

/// A snapshot of local hits, never a provider address or part of the persisted workspace.
public struct SearchPaneResults: Sendable {
    public let query: String
    public let roots: [URL]
    public private(set) var urls: [URL]
    private var listed = SearchSourcePins()

    public init(query: String, roots: [URL], urls: [URL]) {
        self.query = query
        self.roots = roots
        self.urls = urls
    }

    /// Recheck only the captured paths. A refresh must not silently add new matches.
    public func listing() async throws -> PaneListing {
        let task = Task.detached(priority: .userInitiated) {
            var seen = Set<PaneEntryID>()
            var entries = [PaneEntry]()
            for url in urls where url.isFileURL {
                try Task.checkCancellation()
                let url = url.standardizedFileURL
                let id = PaneEntryID.local(url.path)
                guard url.path != "/", seen.insert(id).inserted else { continue }
                guard let (identity, info) = SearchSourceIdentity.read(url),
                      listed.isEmpty || listed[url.path] == identity else { continue }
                let kind: PaneEntryKind
                switch info.st_mode & S_IFMT {
                case S_IFDIR: kind = .directory
                case S_IFLNK: kind = .symbolicLink
                case S_IFREG: kind = .file
                default: continue
                }
                let date = TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9
                // Foundation can infer a trailing slash from a symlink's target.
                // Keep the link itself as the operation source.
                let source = URL(fileURLWithPath: url.path, isDirectory: kind == .directory)
                var entry = PaneEntry(id: id, reference: .local(source), name: url.lastPathComponent,
                    kind: kind, size: UInt64(clamping: info.st_size), modifiedAt: Date(timeIntervalSince1970: date),
                    localIdentity: identity.item)
                entry.searchIdentity = identity
                entries.append(entry)
            }
            return PaneListing(entries: entries, capabilities: [.rename, .delete, .write])
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// Only a committed generation can change membership. A replacement at the
    /// same path is a different hit and must not inherit marks or cursor actions.
    public mutating func recordListing(_ listing: PaneListing) {
        listed = SearchSourcePins(listing.entries)
        urls = listing.entries.compactMap { entry in
            guard case .local(let url) = entry.reference else { return nil }
            return url
        }
    }

    public mutating func recordRenames(_ replacements: [String: URL]) {
        let old = listed
        listed = [:]
        urls = urls.map { url in
            let renamed = replacements[url.path] ?? url
            listed[renamed.path] = old[url.path]
            return renamed
        }
    }
}

/// Both facts are read via one parent descriptor. Checking the parent also
/// rejects a redirected path to another hard link of the same inode.
public struct SearchSourceIdentity: Codable, Equatable, Sendable {
    let item: LocalListingIdentity
    let parent: LocalListingIdentity

    static func read(_ url: URL, in directory: Int32? = nil) -> (Self, stat)? {
        let fd = directory ?? Darwin.open(url.deletingLastPathComponent().path, O_EXEC | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { if directory == nil { _ = Darwin.close(fd) } }
        var folder = stat(), info = stat()
        guard fstat(fd, &folder) == 0, fstatat(fd, url.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        return (Self(item: LocalListingIdentity(info), parent: LocalListingIdentity(folder)), info)
    }

    func require(_ url: URL, in directory: Int32? = nil) throws {
        guard Self.read(url, in: directory)?.0 == self else {
            throw LocalFileOperations.listedSourceChanged(url)
        }
    }
}

public typealias SearchSourcePins = [String: SearchSourceIdentity]

extension Dictionary where Key == String, Value == SearchSourceIdentity {
    public init(_ entries: [PaneEntry]) {
        self.init()
        for entry in entries {
            if case .local(let url) = entry.reference, let identity = entry.searchIdentity {
                self[url.path] = identity
            }
        }
    }

    func validateSources() throws {
        for (path, identity) in self {
            try identity.require(URL(fileURLWithPath: path, isDirectory: false))
        }
    }
}

/// A flat selection can include both a folder and its descendants. Moving or staging
/// either changes paths relied on by the rest of the operation.
public enum LocalSelectionConflict: Equatable, Sendable {
    case nestedItems
    case duplicateName(String)

    public static func containsNestedItems(_ urls: [URL]) -> Bool {
        guard urls.count > 1 else { return false }
        let paths = Set(urls.map { $0.standardizedFileURL.path })
        var checked = Set<String>()
        for url in urls {
            var parent = url.standardizedFileURL.deletingLastPathComponent().path
            while !parent.isEmpty && checked.insert(parent).inserted {
                if paths.contains(parent) { return true }
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        return false
    }

    public static func check(_ operation: PaneOperation) -> Self? {
        guard operation.sources.count > 1 else { return nil }
        let urls = operation.sources.compactMap { source -> URL? in
            if case .local(let url) = source { return url }
            return nil
        }
        guard let first = urls.first, urls.contains(where: {
            $0.deletingLastPathComponent().path != first.deletingLastPathComponent().path
        }) else { return nil }
        if containsNestedItems(urls) { return .nestedItems }
        guard [.copy, .move, .pack].contains(operation.kind) else { return nil }
        let caseSensitive: Bool
        if case .local(let directory) = operation.destination, operation.kind != .pack || operation.packOptions.separateArchives {
            caseSensitive = LocalBatchRenameFileSystem().isCaseSensitive(at: directory)
        } else {
            // Provider case rules may be unknown. Avoid relying on overwrite decisions
            // to reconcile two outputs of the very same operation.
            caseSensitive = false
        }
        var names = Set<String>()
        for url in urls {
            let name = operation.kind == .pack && operation.packOptions.separateArchives
                ? operation.packOptions.format.archiveFilename(for: url.lastPathComponent)
                : url.lastPathComponent
            let key = caseSensitive ? name : name.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            guard names.insert(key).inserted else { return .duplicateName(name) }
        }
        return nil
    }
}
