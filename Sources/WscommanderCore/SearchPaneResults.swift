import Darwin
import Foundation

/// A local result bound to the item and parent observed by the search worker.
public struct SearchPaneHit: Equatable, Sendable {
    public let url: URL
    let identity: SearchSourceIdentity

    init(url: URL, identity: SearchSourceIdentity) {
        self.url = url
        self.identity = identity
    }

    /// Spotlight may report an old path. Require its creation date to agree
    /// with the local item before pinning it, allowing whole-second index dates.
    public init?(indexedURL url: URL, creationDate: Date?) {
        guard let creationDate, let hit = Self(capturing: url) else { return nil }
        let item = hit.identity.item
        let seconds = TimeInterval(item.birthSeconds)
        let birth = seconds + TimeInterval(item.birthNanoseconds) / 1e9
        let indexed = creationDate.timeIntervalSince1970
        guard indexed == seconds || abs(indexed - birth) < 0.000001 else { return nil }
        self = hit
    }

    public init?(capturing url: URL) {
        guard url.isFileURL else { return nil }
        let url = url.standardizedFileURL
        guard url.path != "/", let (identity, info) = SearchSourceIdentity.read(url),
              [S_IFREG, S_IFDIR, S_IFLNK].contains(info.st_mode & S_IFMT) else { return nil }
        self.init(url: url, identity: identity)
    }
}

/// A snapshot of local hits, never a provider address or part of the persisted workspace.
public struct SearchPaneResults: Sendable {
    public let query: String
    public let roots: [URL]
    private var hits: [SearchPaneHit]
    public var urls: [URL] { hits.map(\.url) }
    public var isEmpty: Bool { hits.isEmpty }

    public init(query: String, roots: [URL], hits: [SearchPaneHit]) {
        self.query = query
        self.roots = roots
        self.hits = hits
    }

    /// For callers taking a snapshot now. Completed searches must pass their original hits.
    public init(query: String, roots: [URL], urls: [URL]) {
        self.init(query: query, roots: roots, hits: urls.compactMap(SearchPaneHit.init(capturing:)))
    }

    /// Recheck only the captured paths. A refresh must not silently add new matches.
    public func listing() async throws -> PaneListing {
        let task = Task.detached(priority: .userInitiated) {
            var seen = Set<PaneEntryID>()
            var entries = [PaneEntry]()
            for hit in hits {
                try Task.checkCancellation()
                let url = hit.url
                let id = PaneEntryID.local(url.path)
                guard url.path != "/", seen.insert(id).inserted else { continue }
                guard let (identity, info) = SearchSourceIdentity.read(url),
                      hit.identity == identity else { continue }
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
        hits = listing.entries.compactMap { entry in
            guard case .local(let url) = entry.reference, let identity = entry.searchIdentity else { return nil }
            return SearchPaneHit(url: url, identity: identity)
        }
    }

    public mutating func recordRenames(_ replacements: [String: URL]) {
        // Apply the whole mapping simultaneously. An overwritten destination loses
        // its old identity regardless of row order, while swaps keep both sources.
        let destinations = Set(replacements.values.map(\.path))
        hits = hits.compactMap { hit in
            if let renamed = replacements[hit.url.path] {
                return SearchPaneHit(url: renamed, identity: hit.identity)
            }
            return destinations.contains(hit.url.path) ? nil : hit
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
