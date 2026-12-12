import Foundation

/// The selected entry as it was before the user edited its name.
public struct InteractiveRenameSource: Sendable {
    @TaskLocal static var current: InteractiveRenameSource?
    static let smbBackupNamePrefix = "wscommander-rename-backup-"

    private let entry: PaneEntry
    let localVersion: LocalFileOperations.EntryVersion?
    let localParent: StagedEntry.Identity?
    var remoteSessionGeneration: UUID? { entry.remoteSessionGeneration }
    public var reference: PaneEntryReference { entry.reference }

    public init(capturing entry: PaneEntry) async throws {
        self.entry = entry
        switch entry.reference {
        case .local(let url):
            let (version, parent) = try LocalFileOperations().entryAndParent(at: url)
            localVersion = version
            localParent = parent
        case .archive(let url, _):
            localVersion = try Self.captureVersion(at: url.resolvingSymlinksInPath())
            localParent = nil
        case .remote:
            guard entry.remoteSessionGeneration != nil else { throw InteractiveRenameError.sourceChanged }
            localVersion = nil
            localParent = nil
        }
    }

    public func validateName(_ name: String) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name != ".", name != "..", !name.contains("/"), !name.contains(":"), !name.contains("\0") else {
            throw InteractiveRenameError.invalidName
        }
        // A Windows remote may interpret a backslash as a directory separator.
        if case .remote = reference, name.contains("\\") { throw InteractiveRenameError.invalidName }
        if case .local = reference, TransferDestinationResolver.isTooLongName(name) {
            throw TransferDestinationError.nameTooLong(name)
        }
    }

    func requireUnchangedRemoteEntry(in listing: [RemoteEntry]) throws {
        guard let current = listing.first(where: { $0.name == entry.name }),
              (current.isSymlink ? .symbolicLink : current.isDirectory ? .directory : .file) == entry.kind,
              current.size == entry.size, current.modified == entry.modifiedAt,
              current.permissions == entry.attributes else {
            throw InteractiveRenameError.sourceChanged
        }
    }

    private static func captureVersion(at url: URL) throws -> LocalFileOperations.EntryVersion {
        guard let version = try LocalFileOperations().entryVersion(at: url) else {
            throw InteractiveRenameError.sourceChanged
        }
        return version
    }
}

enum InteractiveRenameError: LocalizedError {
    case invalidName, sourceChanged, destinationChanged, overlappingOperation, remoteBusy, renameInProgress

    var errorDescription: String? {
        switch self {
        case .invalidName:
            String(localized: "Enter a valid single-item name.", bundle: .main)
        case .sourceChanged:
            String(localized: "The item changed while the rename was open. Select it again to rename it.", bundle: .main)
        case .destinationChanged:
            String(localized: "The existing item changed while the rename was open. Try again.", bundle: .main)
        case .overlappingOperation:
            String(localized: "An active file operation uses this item or its destination. Finish or cancel that operation and try again.", bundle: .main)
        case .remoteBusy:
            String(localized: "The remote connection is busy. Finish or cancel its current operation and try again.", bundle: .main)
        case .renameInProgress:
            String(localized: "Another rename is in progress. Try again when it finishes.", bundle: .main)
        }
    }
}

/// The paths and remote sessions used by an admitted operation. A directory covers its descendants.
/// A local transfer owns its known output trees, Keep Both names, and staging names. Use the
/// destination directory when a provider or operation can write additional outputs there.
/// Known outputs also contribute their identities to catch hard links outside those paths.
enum AdmittedOperation: Sendable {
    case file(FileOperation), pane(PaneOperation)

    struct Scope: Sendable {
        private let localPaths: Set<[String]>
        private let localIdentities: Set<StagedEntry.Identity>
        private let remoteProfiles: Set<String>
        private let staging: [StagingAccess]
        private let transferSiblingsByParent: [[String]: Set<String>]

        fileprivate init(_ locations: [PaneLocation], archiveWrites: Set<URL> = [], localTransferOutputs: [URL] = []) {
            let outputs = localTransferOutputs.map(LocalAccess.init)
            let paths = outputs + locations.compactMap {
                switch $0 {
                case .local(let url), .archive(let url, _): LocalAccess(url)
                case .remote: nil
                }
            }
            localPaths = Set(paths.flatMap(\.paths))
            localIdentities = Set(paths.flatMap(\.identities))
            transferSiblingsByParent = outputs.flatMap(\.paths).reduce(into: [:]) { siblings, path in
                guard let name = path.last else { return }
                siblings[Array(path.dropLast()), default: []].insert(name)
            }
            remoteProfiles = Set(locations.compactMap {
                if case .remote(let id, _) = $0 { return id }
                return nil
            })
            var staging = Set(archiveWrites.map {
                StagingAccess(in: $0.deletingLastPathComponent(), prefix: ".wscommander-")
            })
            if locations.contains(where: { if case .archive = $0 { true } else { false } }) || !remoteProfiles.isEmpty {
                let temporaryDirectory = FileManager.default.temporaryDirectory
                staging.insert(StagingAccess(in: temporaryDirectory, prefix: "wscommander-"))
                staging.insert(StagingAccess(in: temporaryDirectory, prefix: StagedEntry.Workshop.namePrefix))
            }
            self.staging = Array(staging)
        }

        func overlaps(_ other: Scope) -> Bool {
            !remoteProfiles.isDisjoint(with: other.remoteProfiles)
                || !localIdentities.isDisjoint(with: other.localIdentities)
                || localPaths.contains(where: other.covers)
                || other.localPaths.contains(where: covers)
                || overlapsTransferSiblings(in: other.localPaths)
                || other.overlapsTransferSiblings(in: localPaths)
                || staging.contains { $0.overlaps(other.localPaths) }
                || other.staging.contains { $0.overlaps(localPaths) }
        }

        private func covers(_ path: [String]) -> Bool {
            var prefix = path
            while !prefix.isEmpty {
                if localPaths.contains(prefix) { return true }
                prefix.removeLast()
            }
            return false
        }

        private func overlaps(_ access: LocalAccess) -> Bool {
            !localIdentities.isDisjoint(with: access.identities)
                || access.paths.contains(where: covers)
                || localPaths.contains { path in access.paths.contains { path.starts(with: $0) } }
                || overlapsTransferSiblings(in: access.paths)
                || staging.contains { $0.overlaps(access.paths) }
        }

        func conflict(with rename: RenameAccess) -> InteractiveRenameError? {
            switch rename {
            case .remote(let profile):
                return remoteProfiles.contains(profile) ? .remoteBusy : nil
            case .local(let sourcePath, let targetPath):
                return overlaps(sourcePath) || overlaps(targetPath)
                    || Self.overlapsSiblingNames(of: targetPath, in: localPaths, keepBoth: true) ? .overlappingOperation : nil
            case .archive(let archivePath, let scratch):
                return overlaps(archivePath) || Self.overlapsSiblingNames(of: archivePath, in: localPaths, keepBoth: false)
                    || scratch.overlaps(localPaths)
                    ? .overlappingOperation : nil
            }
        }

        private static func overlapsSiblingNames(of entry: LocalAccess, in paths: Set<[String]>, keepBoth: Bool) -> Bool {
            entry.paths.contains { path in
                guard let name = path.last else { return false }
                let parent = path.dropLast()
                return paths.contains { accessed in
                    guard accessed.count > parent.count, accessed.starts(with: parent) else { return false }
                    let sibling = accessed[parent.count]
                    return sibling.hasPrefix(".wscommander-") || (keepBoth && (
                        sibling.hasPrefix(InteractiveRenameSource.smbBackupNamePrefix)
                        || ConflictNaming.isKeepBothName(sibling, for: name, isDirectory: false)
                        || ConflictNaming.isKeepBothName(sibling, for: name, isDirectory: true)
                    ))
                }
            }
        }

        private func overlapsTransferSiblings(in paths: Set<[String]>) -> Bool {
            guard !transferSiblingsByParent.isEmpty else { return false }
            return paths.contains { path in
                for index in path.indices {
                    guard let outputs = transferSiblingsByParent[Array(path[..<index])] else { continue }
                    let candidate = path[index]
                    if candidate.hasPrefix(".wscommander-") { return true }
                    for isDirectory in [false, true] {
                        if let base = ConflictNaming.baseName(forKeepBothName: candidate, isDirectory: isDirectory),
                           outputs.contains(base) { return true }
                    }
                }
                return false
            }
        }
    }

    enum RenameAccess: Sendable {
        case local(source: LocalAccess, target: LocalAccess)
        case archive(LocalAccess, scratch: StagingAccess)
        case remote(profile: String)

        init(source: PaneEntryReference, newName: String) {
            switch source {
            case .local(let url):
                self = .local(source: LocalAccess(url), target: LocalAccess(url.deletingLastPathComponent().appendingPathComponent(newName)))
            case .archive(let url, _):
                self = .archive(LocalAccess(url), scratch: StagingAccess(in: FileManager.default.temporaryDirectory, prefix: "wscommander-"))
            case .remote(let profile, _): self = .remote(profile: profile)
            }
        }
    }

    /// Each staging path gets its own exclusive random name. Guard against an operation
    /// explicitly touching that namespace while allowing unrelated entries next to it.
    struct StagingAccess: Hashable, Sendable {
        let directories: Set<[String]>
        let prefix: String

        init(in directory: URL, prefix: String) {
            directories = LocalAccess(directory).paths
            self.prefix = prefix
        }

        func overlaps(_ paths: Set<[String]>) -> Bool {
            directories.contains { directory in
                paths.contains { path in
                    guard !directory.starts(with: path) else { return true }
                    return path.count > directory.count && path.starts(with: directory) && path[directory.count].hasPrefix(prefix)
                }
            }
        }
    }

    var scope: Scope {
        switch self {
        case .file(let operation):
            switch operation {
            case .copy(let sources, let directory), .move(let sources, let directory):
                let targets = sources.map { directory.appendingPathComponent($0.lastPathComponent) }
                return Scope(sources.map(PaneLocation.local), localTransferOutputs: targets)
            case .copyItem(let source, let target), .moveItem(let source, let target):
                return Scope([.local(source)], localTransferOutputs: [target])
            case .rename(let source, let target):
                return Scope([.local(source), .local(target), .local(target.deletingLastPathComponent())])
            case .createDirectory(let directory):
                return Scope([.local(directory)])
            case .deduplicate(let plan, _):
                return Scope(plan.pairs.flatMap { [.local($0.keeper.url), .local($0.target.url.deletingLastPathComponent())] })
            case .trash(let sources, _):
                return Scope(sources.map(PaneLocation.local))
            }
        case .pane(let operation):
            var archiveWrites: Set<URL> = []
            var localTransferOutputs: [URL] = []
            var locations = operation.sources.flatMap { source -> [PaneLocation] in
                switch source {
                case .local(let url):
                    guard operation.kind == .rename, let name = operation.name else { return [.local(url)] }
                    let parent = url.deletingLastPathComponent()
                    return [.local(url), .local(parent), .local(parent.appendingPathComponent(name))]
                case .archive(let url, let path):
                    switch operation.kind {
                    case .move, .rename, .delete: archiveWrites.insert(url)
                    default: break
                    }
                    return [.archive(archiveURL: url, innerPath: path)]
                case .remote(let id, let path): return [.remote(profileID: id, path: path)]
                }
            }
            if let destination = operation.destination {
                switch destination {
                case .local(let directory):
                    let outputs = operation.localOutputNames.map { directory.appendingPathComponent($0) }
                    if !outputs.isEmpty, operation.isLocalCopyOrMove {
                        localTransferOutputs = outputs
                        // Direct Copy uses a directory on the source Mac's mount. Hold the
                        // local spelling of that directory too while a worker can write into it.
                        if operation.directCopy != nil { locations.append(destination) }
                    } else {
                        if operation.kind != .createDirectory || outputs.isEmpty { locations.append(destination) }
                        locations += outputs.map(PaneLocation.local)
                    }
                case .archive(let url, _):
                    archiveWrites.insert(url)
                    locations.append(destination)
                case .remote:
                    locations.append(destination)
                }
            }
            return Scope(locations, archiveWrites: archiveWrites, localTransferOutputs: localTransferOutputs)
        }
    }

    struct LocalAccess: Sendable {
        let paths: Set<[String]>
        let identities: Set<StagedEntry.Identity>

        init(_ url: URL) {
            let requested = url.standardizedFileURL
            let physical = requested.resolvingSymlinksInPath()
            // Resolve the parent separately for a name that does not exist yet.
            let parent = requested.deletingLastPathComponent().resolvingSymlinksInPath()
            let withPhysicalParent = parent.appendingPathComponent(requested.lastPathComponent)
            let locale = Locale(identifier: "en_US_POSIX")
            paths = Set([requested, physical, withPhysicalParent].map { url in
                url.pathComponents.map { $0.folding(options: .caseInsensitive, locale: locale) }
            })
            identities = Set(Set([requested, physical]).compactMap(StagedEntry.identity(at:)))
        }
    }
}

private extension PaneOperation {
    var isLocalCopyOrMove: Bool {
        guard kind == .copy || kind == .move else { return false }
        return sources.allSatisfy { if case .local = $0 { true } else { false } }
    }

    var localOutputNames: [String] {
        switch kind {
        case .createDirectory:
            return name.map { [$0] } ?? []
        case .copy, .move:
            if let name { return [name] }
            return sources.compactMap {
                switch $0 {
                case .local(let url): url.lastPathComponent
                case .remote(_, let path): (path as NSString).lastPathComponent
                case .archive(_, let path): path.isEmpty ? nil : (path as NSString).lastPathComponent
                }
            }
        case .pack:
            let names = packOptions.separateArchives ? sources.compactMap { source -> String? in
                guard case .local(let url) = source else { return nil }
                return url.lastPathComponent
            } : name.map { [$0] } ?? []
            return names.map { packOptions.format.archiveFilename(for: $0) }
        case .rename, .delete, .extractFromArchive:
            return []
        }
    }
}
