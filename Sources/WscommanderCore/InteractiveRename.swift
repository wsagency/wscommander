import Foundation

/// The selected entry as it was before the user edited its name.
public struct InteractiveRenameSource: Sendable {
    @TaskLocal static var current: InteractiveRenameSource?

    private let entry: PaneEntry
    let localVersion: LocalFileOperations.EntryVersion?
    public var reference: PaneEntryReference { entry.reference }

    public init(capturing entry: PaneEntry) async throws {
        self.entry = entry
        switch entry.reference {
        case .local(let url):
            localVersion = try Self.captureVersion(at: url)
        case .archive(let url, _):
            localVersion = try Self.captureVersion(at: url.resolvingSymlinksInPath())
        case .remote:
            localVersion = nil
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

/// The paths used by the running FIFO operation. A directory root covers its descendants.
/// A transfer owns its destination directory because merge, Keep Both, and staging can write
/// names other than the initially requested one.
enum AdmittedOperation: Sendable {
    case file(FileOperation), pane(PaneOperation)

    struct Scope: Sendable {
        private let localPaths: Set<[String]>
        private let localIdentities: Set<StagedEntry.Identity>
        private let remoteProfiles: Set<String>

        fileprivate init(_ locations: [PaneLocation]) {
            let paths = locations.compactMap {
                switch $0 {
                case .local(let url), .archive(let url, _): LocalAccess(url)
                case .remote: nil
                }
            }
            localPaths = Set(paths.flatMap(\.paths))
            localIdentities = Set(paths.flatMap(\.identities))
            remoteProfiles = Set(locations.compactMap {
                if case .remote(let id, _) = $0 { return id }
                return nil
            })
        }

        func overlaps(_ other: Scope) -> Bool {
            !remoteProfiles.isDisjoint(with: other.remoteProfiles)
                || !localIdentities.isDisjoint(with: other.localIdentities)
                || localPaths.contains(where: other.covers)
                || other.localPaths.contains(where: covers)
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
        }

        func conflict(with rename: RenameAccess) -> InteractiveRenameError? {
            switch rename {
            case .remote(let profile):
                return remoteProfiles.contains(profile) ? .remoteBusy : nil
            case .local(let sourcePath, let targetPath):
                return overlaps(sourcePath) || overlaps(targetPath)
                    || overlapsSiblingNames(of: targetPath, keepBoth: true) ? .overlappingOperation : nil
            case .archive(let archivePath):
                return overlaps(archivePath) || overlapsSiblingNames(of: archivePath, keepBoth: false)
                    ? .overlappingOperation : nil
            }
        }

        private func overlapsSiblingNames(of entry: LocalAccess, keepBoth: Bool) -> Bool {
            entry.paths.contains { path in
                guard let name = path.last else { return false }
                let parent = path.dropLast()
                return localPaths.contains { accessed in
                    guard accessed.count > parent.count, accessed.starts(with: parent) else { return false }
                    let sibling = accessed[parent.count]
                    return sibling.hasPrefix(".wscommander-") || (keepBoth && (
                        ConflictNaming.isKeepBothName(sibling, for: name, isDirectory: false)
                        || ConflictNaming.isKeepBothName(sibling, for: name, isDirectory: true)
                    ))
                }
            }
        }
    }

    enum RenameAccess: Sendable {
        case local(source: LocalAccess, target: LocalAccess)
        case archive(LocalAccess)
        case remote(profile: String)

        init(source: PaneEntryReference, newName: String) {
            switch source {
            case .local(let url):
                self = .local(source: LocalAccess(url), target: LocalAccess(url.deletingLastPathComponent().appendingPathComponent(newName)))
            case .archive(let url, _): self = .archive(LocalAccess(url))
            case .remote(let profile, _): self = .remote(profile: profile)
            }
        }
    }

    var scope: Scope { Scope(accessedLocations) }

    private var accessedLocations: [PaneLocation] {
        switch self {
        case .file(let operation):
            switch operation {
            case .copy(let sources, let directory), .move(let sources, let directory):
                return sources.map(PaneLocation.local) + [.local(directory)]
                    + sources.map { .local(directory.appendingPathComponent($0.lastPathComponent)) }
            case .copyItem(let source, let target), .moveItem(let source, let target), .rename(let source, let target):
                return [.local(source), .local(target), .local(target.deletingLastPathComponent())]
            case .createDirectory(let directory):
                return [.local(directory)]
            case .trash(let sources, _):
                return sources.map(PaneLocation.local)
            }
        case .pane(let operation):
            var locations = operation.sources.flatMap { source -> [PaneLocation] in
                switch source {
                case .local(let url):
                    guard operation.kind == .rename, let name = operation.name else { return [.local(url)] }
                    let parent = url.deletingLastPathComponent()
                    return [.local(url), .local(parent), .local(parent.appendingPathComponent(name))]
                case .archive(let url, let path):
                    let archive = PaneLocation.archive(archiveURL: url, innerPath: path)
                    switch operation.kind {
                    case .move, .rename, .delete: return [archive, .local(url.deletingLastPathComponent())]
                    default: return [archive]
                    }
                case .remote(let id, let path): return [.remote(profileID: id, path: path)]
                }
            }
            if let destination = operation.destination {
                switch destination {
                case .local(let directory):
                    let names = operation.localOutputNames
                    if operation.kind != .createDirectory || names.isEmpty { locations.append(destination) }
                    locations += names.map { .local(directory.appendingPathComponent($0)) }
                case .archive(let url, _):
                    locations += [destination, .local(url.deletingLastPathComponent())]
                case .remote:
                    locations.append(destination)
                }
            }
            return locations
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
