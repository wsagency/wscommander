import Foundation

/// The selected entry as it was before the user edited its name.
public struct InteractiveRenameSource: Sendable {
    @TaskLocal static var current: InteractiveRenameSource?

    private let entry: PaneEntry
    let localVersion: LocalFileOperations.EntryVersion?
    let localParent: StagedEntry.Identity?
    var remoteSessionGeneration: UUID? { entry.remoteSessionGeneration }
    public var reference: PaneEntryReference { entry.reference }

    public init(capturing entry: PaneEntry) async throws {
        self.entry = entry
        switch entry.reference {
        case .local(let url):
            let (version, parent) = try LocalFileOperations().interactiveRenameSnapshot(at: url)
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

/// The paths used by the running FIFO operation. A directory root covers its descendants.
/// A transfer owns its destination directory because merge, Keep Both, and staging can write
/// names other than the initially requested one.
enum AdmittedOperation: Sendable {
    case file(FileOperation), pane(PaneOperation)

    struct Scope: Sendable {
        private let localPaths: [LocalAccess]
        private let remoteProfiles: Set<String>

        fileprivate init(_ locations: [PaneLocation]) {
            localPaths = locations.compactMap {
                switch $0 {
                case .local(let url), .archive(let url, _): LocalAccess(url)
                case .remote: nil
                }
            }
            remoteProfiles = Set(locations.compactMap {
                if case .remote(let id, _) = $0 { return id }
                return nil
            })
        }

        func conflict(with rename: RenameAccess) -> InteractiveRenameError? {
            switch rename {
            case .remote(let profile):
                return remoteProfiles.contains(profile) ? .remoteBusy : nil
            case .local(let sourcePath, let targetPath):
                return localPaths.contains {
                    $0.overlaps(sourcePath) || $0.overlaps(targetPath) || $0.overlapsKeepBothName(for: targetPath)
                } ? .overlappingOperation : nil
            case .archive(let archivePath):
                return localPaths.contains { $0.overlaps(archivePath) } ? .overlappingOperation : nil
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
            case .copyItem(let source, let target), .moveItem(let source, let target), .rename(let source, let target):
                return [.local(source), .local(target.deletingLastPathComponent())]
            case .createDirectory(let directory):
                return [.local(directory)]
            case .trash(let sources, _):
                return sources.map(PaneLocation.local)
            }
        case .pane(let operation):
            var locations = operation.sources.map { source -> PaneLocation in
                switch source {
                case .local(let url):
                    if operation.kind == .rename { return .local(url.deletingLastPathComponent()) }
                    return .local(url)
                case .archive(let url, let path): return .archive(archiveURL: url, innerPath: path)
                case .remote(let id, let path): return .remote(profileID: id, path: path)
                }
            }
            if let destination = operation.destination {
                if operation.kind == .createDirectory, case .local(let directory) = destination, let name = operation.name {
                    locations.append(.local(directory.appendingPathComponent(name)))
                } else {
                    locations.append(destination)
                }
            }
            return locations
        }
    }

    struct LocalAccess: Sendable {
        let paths: [[String]]
        let identity: StagedEntry.Identity?

        init(_ url: URL) {
            let requested = url.standardizedFileURL
            let physical = requested.resolvingSymlinksInPath()
            // Resolve the parent separately for a name that does not exist yet.
            let parent = requested.deletingLastPathComponent().resolvingSymlinksInPath()
            let withPhysicalParent = parent.appendingPathComponent(requested.lastPathComponent)
            let locale = Locale(identifier: "en_US_POSIX")
            paths = [requested, physical, withPhysicalParent].map { url in
                url.pathComponents.map { $0.folding(options: .caseInsensitive, locale: locale) }
            }
            identity = StagedEntry.identity(at: requested)
        }

        func overlaps(_ other: Self) -> Bool {
            if let identity, identity == other.identity { return true }
            return paths.contains { path in
                other.paths.contains { $0.starts(with: path) || path.starts(with: $0) }
            }
        }

        /// Keep Both can also select a sibling that a running copy is reading.
        func overlapsKeepBothName(for target: Self) -> Bool {
            target.paths.contains { targetPath in
                guard let name = targetPath.last else { return false }
                let parent = targetPath.dropLast()
                return paths.contains { path in
                    guard path.count > parent.count, path.starts(with: parent) else { return false }
                    let candidate = path[parent.count]
                    return ConflictNaming.isKeepBothName(candidate, for: name, isDirectory: false)
                        || ConflictNaming.isKeepBothName(candidate, for: name, isDirectory: true)
                }
            }
        }
    }
}
