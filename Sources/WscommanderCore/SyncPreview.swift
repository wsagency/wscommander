import Foundation
import Darwin

public struct SyncRow: Sendable {
    public let path: String
    public let category: SyncCategory
    public internal(set) var action: SyncRule
    public let renamedFrom: String?
    let pair: SyncPair
    fileprivate var requiredBy: Set<String> = []

    /// Derived parent creations follow the selected conflict resolutions. Normal directory
    /// actions remain independently selectable.
    public var isRestorationParent: Bool { !requiredBy.isEmpty }
    public func selected(by paths: Set<String>) -> Bool {
        isRestorationParent ? !requiredBy.isDisjoint(with: paths) : paths.contains(path)
    }

    var writesLeft: Bool { action == .copyLeft || action == .removeLeft }

    public var resolutions: [SyncRule] {
        guard category == .conflict && !pair.isDirectory else { return [] }
        if pair.left == nil { return [.skip, .copyLeft, .removeRight] }
        if pair.right == nil { return [.skip, .copyRight, .removeLeft] }
        return [.skip, .copyRight, .copyLeft]
    }

    public var replacesOrRemoves: Bool {
        switch action {
        case .copyRight: return pair.right != nil
        case .copyLeft: return pair.left != nil
        case .removeLeft, .removeRight: return true
        case .skip: return false
        }
    }
}

/// Only the scanner can produce a preview. The UI can select rows, never substitute paths.
public struct SyncPreview: Sendable {
    public let profile: SyncProfile
    public internal(set) var rows: [SyncRow]
    /// Only two-way file conflicts can override the planner, and only with a valid source.
    public mutating func resolve(_ path: String, with rule: SyncRule) {
        guard profile.mode == .twoWay, let index = rows.firstIndex(where: { $0.path == path }),
              rows[index].resolutions.contains(rule) else { return }
        rows[index].action = rule
        // A delete/edit conflict protects its whole parent chain from automatic removal.
        // Restore only the missing directories this file needs, never a sibling subtree.
        var parent = (path as NSString).deletingLastPathComponent
        var ancestorIndex = index
        while !parent.isEmpty, let i = rows[..<ancestorIndex].lastIndex(where: { $0.path == parent }) {
            let pair = rows[i].pair
            guard pair.isDirectory, pair.left == nil || pair.right == nil else { break }
            let direction: SyncRule = pair.left == nil ? .copyLeft : .copyRight
            if rows[i].isRestorationParent || rows[i].action == .skip {
                if rule == direction { rows[i].requiredBy.insert(path) }
                else { rows[i].requiredBy.remove(path) }
                rows[i].action = rows[i].isRestorationParent ? direction : .skip
            }
            ancestorIndex = i
            parent = (parent as NSString).deletingLastPathComponent
        }
    }

    public var expiredVersions: Int { expired.count }
    let store: SyncProfileStore
    let containsStaging: Bool
    let savedProfile: SyncStamp?
    let state: SyncCheckpoint
    let roots: [SyncIdentity]
    let histories: [SyncHistory]
    let entries: [String: SyncPair]
    let expired: [SyncVersion]
    let vanished: Set<String>
}

private struct SyncPatterns {
    struct Pattern {
        let directoryOnly: Bool
        let fullPath: Bool
        let matcher: FileNamePattern.Matcher
    }
    let patterns: [Pattern]
    init(_ text: String) {
        patterns = text.split(separator: ";").compactMap {
            var token = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { return nil }
            let folder = token.hasSuffix("/")
            if folder { token.removeLast() }
            return Pattern(directoryOnly: folder, fullPath: token.contains("/"), matcher: .init(patterns: token))
        }
    }
    func matches(_ path: String, directory: Bool, explicitFolder: Bool = false) -> Bool {
        let name = (path as NSString).lastPathComponent
        return patterns.contains {
            (!explicitFolder || $0.directoryOnly) && (!$0.directoryOnly || directory)
                && $0.matcher.matches($0.fullPath ? path : name)
        }
    }
}

extension DirectorySync {
    static let historyName = ".wscommander-versions"

    private static func isReserved(_ name: String) -> Bool {
        let folded = name.lowercased()
        return folded == historyName || isStagingName(folded)
    }

    public func preview(_ profile: SyncProfile, store: SyncProfileStore) throws -> SyncPreview {
        try Task.checkCancellation()
        try profile.validate()
        guard !store.overlapsRoots(profile) else { throw SyncFailure.unsafeRoots }
        let roots = try [profile.left, profile.right].map { url -> SyncIdentity in
            guard !url.resolvingSymlinksInPath().pathComponents.contains(where: Self.isReserved),
                  ProtectedLocations().refusal(for: url.path) == nil,
                  let stamp = try SyncStamp.read(url), stamp.identity.directory else { throw SyncFailure.unsafeRoots }
            return stamp.identity
        }
        let state = try store.checkpoint(profile)
        guard roots[0] != roots[1], state.roots.isEmpty || state.roots == roots else { throw SyncFailure.unsafeRoots }
        let histories = try SyncHistory.capture(profile)
        let savedProfile = try store.checkSavedDestinations(profile, roots: roots, history: histories[0].customFolder)
        let include = SyncPatterns(profile.include), exclude = SyncPatterns(profile.exclude)
        var entries: [String: SyncPair] = [:]
        var containsStaging = false
        var ignored = Set<String>()
        var protectedFolders = Set<String>()
        var spellings: [String: String] = [:]

        func protectAncestors(_ path: String) {
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty && protectedFolders.insert(parent).inserted {
                parent = (parent as NSString).deletingLastPathComponent
            }
        }

        // Scan both sides before filtering by size or type. A skipped counterpart is never a deletion.
        func visit(_ folder: URL, prefix: String, side: Int) throws {
            try Task.checkCancellation()
            for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                try Task.checkCancellation()
                let path = prefix + url.lastPathComponent
                // A failed rollback can leave the only copy of a displaced file here.
                // Neither side may propagate the subtree or remove a containing directory.
                if Self.isReserved(url.lastPathComponent) {
                    if url.lastPathComponent.lowercased() != Self.historyName { containsStaging = true }
                    protectAncestors(path)
                    continue
                }
                if let old = spellings[path.lowercased()], !old.utf8.elementsEqual(path.utf8) {
                    throw SyncFailure.unsupported(path)
                }
                spellings[path.lowercased()] = path
                let stamp: SyncStamp
                do {
                    guard let present = try SyncStamp.read(url) else { throw SyncFailure.changed(path) }
                    stamp = present
                } catch SyncFailure.unsupported {
                    ignored.insert(path)
                    protectAncestors(path)
                    continue
                }
                let folder = stamp.identity.directory
                if stamp.identity.device != roots[side].device || exclude.matches(path, directory: folder)
                    || stamp.size > (profile.maximumBytes ?? .max) {
                    ignored.insert(path)
                    protectAncestors(path)
                    continue
                }
                if side == 0 { entries[path, default: SyncPair()].left = stamp }
                else { entries[path, default: SyncPair()].right = stamp }
                if folder && profile.recursive { try visit(url, prefix: path + "/", side: side) }
            }
        }
        try visit(profile.left, prefix: "", side: 0)
        try visit(profile.right, prefix: "", side: 1)
        var included = Set<String>()
        var includedSubtrees = Set<String>()
        var blocked = ignored
        let names = entries.keys.sorted()
        for path in names {
            let parent = (path as NSString).deletingLastPathComponent
            if blocked.contains(parent) { blocked.insert(path) }
            guard !blocked.contains(path), let pair = entries[path] else { continue }
            if let left = pair.left, let right = pair.right, left.identity.directory != right.identity.directory {
                blocked.insert(path)
                included.insert(path)
                continue
            }
            // Only a trailing slash opts an entire folder into the selection. File patterns
            // can still bring in the ancestors of an individual matching descendant.
            let subtree = includedSubtrees.contains(parent)
                || (pair.isDirectory && include.matches(path, directory: true, explicitFolder: true))
            if subtree && pair.isDirectory { includedSubtrees.insert(path) }
            guard include.patterns.isEmpty || subtree || (!pair.isDirectory && include.matches(path, directory: false)) else {
                protectAncestors(path)
                continue
            }
            var ancestor = path
            while !ancestor.isEmpty && included.insert(ancestor).inserted {
                ancestor = (ancestor as NSString).deletingLastPathComponent
            }
        }

        // Two-way checkpoints retain content proofs even in a metadata view. A later deletion must
        // never erase a survivor edited in place with the original size and modification time.
        if profile.method == .content || profile.mode == .twoWay {
            for path in included {
                try Task.checkCancellation()
                func hashed(_ stamp: SyncStamp?, _ root: URL) throws -> SyncStamp? {
                    guard let stamp, !stamp.identity.directory else { return stamp }
                    let result = try SyncStamp.read(root.appendingPathComponent(path), hash: true)
                    var metadata = result
                    metadata?.digest = nil
                    guard metadata == stamp else { throw SyncFailure.changed(path) }
                    return result
                }
                let pair = entries[path]!
                entries[path] = try SyncPair(left: hashed(pair.left, profile.left), right: hashed(pair.right, profile.right))
            }
        }

        let oldNames = Dictionary(grouping: state.common.flatMap { path, pair in
            [pair.left, pair.right].compactMap { $0.map { ($0.identity, path) } }
        }, by: { $0.0 })
        var rows: [SyncRow] = []
        var contestedNames = Set<String>()
        var deletedFolders = Set<String>()
        for path in included.sorted() {
            try Task.checkCancellation()
            let pair = entries[path]!
            var (category, action) = decision(pair, prior: state.common[path], profile: profile)
            if profile.mode == .twoWay {
                let belowDeletion = deletedFolders.contains((path as NSString).deletingLastPathComponent)
                if pair.isDirectory && (belowDeletion || category == .deletedLeft || category == .deletedRight) {
                    deletedFolders.insert(path)
                }
                if belowDeletion && (action == .copyLeft || action == .copyRight) {
                    // A newly created child on the surviving side conflicts with a deleted parent.
                    category = .conflict
                    action = .skip
                }
            }
            if pair.isDirectory && (protectedFolders.contains(path) || !profile.recursive)
                && (action == .removeLeft || action == .removeRight) { action = .skip }
            var renamed: String?
            if profile.mode == .twoWay, (pair.left == nil || pair.right == nil),
               let id = (pair.left ?? pair.right)?.identity, let old = oldNames[id], old.count == 1 {
                let previous = old[0].1
                if previous != path, (pair.left == nil ? entries[previous]?.right : entries[previous]?.left) == nil {
                    renamed = previous
                    // Both names disappeared or the peer edited the original. Copying the
                    // new name automatically would hide a rename/delete or rename/edit conflict.
                    let peer = pair.left == nil ? entries[previous]?.left : entries[previous]?.right
                    let priorPeer = pair.left == nil ? state.common[previous]?.left : state.common[previous]?.right
                    if peer == nil || peer?.digest != priorPeer?.digest {
                        contestedNames.insert(previous)
                        category = .conflict
                        action = .skip
                    }
                }
            }
            rows.append(SyncRow(path: path, category: category, action: action, renamedFrom: renamed, pair: pair))
        }
        // A nonempty directory cannot be removed while a child is skipped or contested.
        for index in rows.indices.reversed() {
            if rows[index].pair.isDirectory && protectedFolders.contains(rows[index].path)
                && (rows[index].action == .removeLeft || rows[index].action == .removeRight) {
                rows[index].action = .skip
            }
            if rows[index].action != .removeLeft && rows[index].action != .removeRight {
                protectAncestors(rows[index].path)
            }
        }

        // Only forget a common path after proving absence on both sides, including hidden/filtered names.
        let vanished = try Set(state.common.keys.filter { path in
            try Task.checkCancellation()
            guard entries[path] == nil, !ignored.contains(path), !contestedNames.contains(path),
                  Self.validPath(path), !path.split(separator: "/").contains(where: { Self.isReserved(String($0)) })
            else { return false }
            return try [profile.left, profile.right].allSatisfy { root in
                var ancestor = root
                for part in path.split(separator: "/") {
                    ancestor.appendPathComponent(String(part))
                    guard let stamp = try SyncStamp.read(ancestor) else { return true }
                    if !stamp.identity.directory { return false }
                }
                return false
            }
        })
        let records = state.versions.filter {
            profile.recoveryPolicy == .versioning && $0.customFolder == histories[$0.left ? 0 : 1].customFolder
        }
        return SyncPreview(profile: profile, rows: rows, store: store, containsStaging: containsStaging,
                           savedProfile: savedProfile, state: state, roots: roots, histories: histories, entries: entries,
                           expired: SyncVersion.expired(records, profile: profile, now: Date()), vanished: vanished)
    }

    static func validPath(_ path: String) -> Bool {
        !path.contains("\0") && path.split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private func decision(_ pair: SyncPair, prior: SyncPair?, profile: SyncProfile) -> (SyncCategory, SyncRule) {
        let category: SyncCategory
        if let l = pair.left, let r = pair.right {
            guard l.identity.directory == r.identity.directory else { return (.incompatible, .skip) }
            if l.equivalent(to: r, profile: profile) && (profile.mode != .twoWay || l.digest == r.digest) {
                return (.equal, .skip)
            }
            let delta = l.modified.time - r.modified.time
            category = abs(delta) <= profile.tolerance ? .conflict : delta > 0 ? .newerLeft : .newerRight
        } else { category = pair.left == nil ? .rightOnly : .leftOnly }

        switch profile.mode {
        case .updateRight: return (category, [.leftOnly, .newerLeft].contains(category) ? .copyRight : .skip)
        case .updateLeft: return (category, [.rightOnly, .newerRight].contains(category) ? .copyLeft : .skip)
        case .mirrorRight: return (category, pair.left == nil ? .removeRight : .copyRight)
        case .mirrorLeft: return (category, pair.right == nil ? .removeLeft : .copyLeft)
        case .custom:
            let rule = profile.rules[category] ?? .skip
            if (pair.left == nil && (rule == .copyRight || rule == .removeLeft))
                || (pair.right == nil && (rule == .copyLeft || rule == .removeRight)) { return (category, .skip) }
            return (category, rule)
        case .twoWay:
            guard let prior else {
                if pair.left == nil { return (.rightOnly, .copyLeft) }
                if pair.right == nil { return (.leftOnly, .copyRight) }
                return (.conflict, .skip)
            }
            func changed(_ current: SyncStamp?, _ old: SyncStamp?) -> Bool {
                guard let current, let old else { return current != old }
                return current.identity.directory != old.identity.directory || current.digest != old.digest
                    || !current.equivalent(to: old, profile: profile)
            }
            let leftChanged = changed(pair.left, prior.left), rightChanged = changed(pair.right, prior.right)
            guard leftChanged != rightChanged else { return (.conflict, .skip) }
            if pair.left == nil { return (.deletedLeft, .removeRight) }
            if pair.right == nil { return (.deletedRight, .removeLeft) }
            return (category, leftChanged ? .copyRight : .copyLeft)
        }
    }
}
