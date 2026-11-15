import Darwin
import Foundation

/// The filesystem facts that destination resolution needs about one path.
public struct TransferDestinationItem: Equatable, Sendable {
    /// Whether the path is a directory after following symbolic links.
    public var isDirectory: Bool
    /// The device and inode of the path itself, without following a final symbolic link.
    public var identity: [UInt64]

    public init(isDirectory: Bool, identity: [UInt64]) {
        self.isDirectory = isDirectory
        self.identity = identity
    }

    /// Reads the item at `url`, or returns `nil` when nothing exists there.
    public static func probe(_ url: URL) -> TransferDestinationItem? {
        var link = stat()
        guard lstat(url.path, &link) == 0 else { return nil }
        var target = stat()
        let isDirectory = stat(url.path, &target) == 0 && target.st_mode & S_IFMT == S_IFDIR
        return TransferDestinationItem(isDirectory: isDirectory, identity: [UInt64(link.st_dev), UInt64(link.st_ino)])
    }
}

/// Where a copy or move sends its local sources.
public enum TransferDestination: Equatable, Sendable {
    /// Every source keeps its name inside this directory.
    case intoDirectory(URL)
    /// The single source becomes exactly this path.
    case item(URL)
}

public enum TransferDestinationError: Error, Equatable, LocalizedError {
    case empty
    case missingDirectory(String)
    case multipleSourcesNeedDirectory(String)

    public var errorDescription: String? {
        switch self {
        case .empty:
            String(localized: "Enter a destination.", bundle: .main,
                   comment: "Copy/move destination error when the destination field is empty.")
        case .missingDirectory(let path):
            String.localizedStringWithFormat(
                String(localized: "The folder “%1$@” does not exist.", bundle: .main,
                       comment: "Copy/move destination error when the destination folder is missing."), path)
        case .multipleSourcesNeedDirectory(let path):
            String.localizedStringWithFormat(
                String(localized: "“%1$@” is not an existing folder. Multiple items can be copied or moved only into an existing folder.",
                       bundle: .main,
                       comment: "Copy/move destination error when several items target a file or missing path."), path)
        }
    }
}

/// Resolves text typed into the copy/move destination field.
///
/// Rules, applied in order:
/// 1. Surrounding whitespace is ignored; an empty destination is an error.
/// 2. `~` and `~/…` expand to the home directory; other relative paths are relative to the source pane's folder.
/// 3. A trailing `/` means "into this folder", which must already exist.
/// 4. With one source, a path naming that source itself (including a case-only variant) targets the item.
/// 5. An existing folder (or a symbolic link to one) receives the sources under their own names.
/// 6. Otherwise a single source is copied/moved to exactly that path, whose parent folder must exist;
///    an existing file there goes through the normal conflict decision.
/// 7. Multiple sources never create a folder implicitly: a missing or non-folder destination is an error.
public enum TransferDestinationResolver {
    public static func resolve(
        _ input: String,
        sources: [URL],
        relativeTo base: URL,
        homeDirectory: URL,
        probe: (URL) -> TransferDestinationItem? = TransferDestinationItem.probe
    ) throws -> TransferDestination {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw TransferDestinationError.empty }
        let wantsDirectory = text.hasSuffix("/")
        let url: URL
        if text == "~" || text.hasPrefix("~/") {
            url = homeDirectory.appendingPathComponent(String(text.dropFirst())).standardizedFileURL
        } else if text.hasPrefix("/") {
            url = URL(fileURLWithPath: text).standardizedFileURL
        } else {
            url = base.appendingPathComponent(text).standardizedFileURL
        }
        let item = probe(url)
        if wantsDirectory {
            guard item?.isDirectory == true else { throw TransferDestinationError.missingDirectory(url.path) }
            return .intoDirectory(url)
        }
        if sources.count == 1, let item, let source = probe(sources[0]), item.identity == source.identity {
            return .item(url)
        }
        if item?.isDirectory == true { return .intoDirectory(url) }
        guard sources.count == 1 else { throw TransferDestinationError.multipleSourcesNeedDirectory(url.path) }
        let parent = url.deletingLastPathComponent()
        guard probe(parent)?.isDirectory == true else { throw TransferDestinationError.missingDirectory(parent.path) }
        return .item(url)
    }

    /// Builds the queued pane operation for a resolved destination.
    ///
    /// A move to a new name in the source's own folder becomes a rename when nothing else occupies the target.
    public static func operation(
        _ kind: PaneOperationKind,
        sources: [URL],
        destination: TransferDestination,
        probe: (URL) -> TransferDestinationItem? = TransferDestinationItem.probe
    ) -> PaneOperation {
        let move = kind == .move
        switch destination {
        case .intoDirectory(let directory):
            let references = sources.map(PaneEntryReference.local)
            return move ? .move(references, to: .local(directory)) : .copy(references, to: .local(directory))
        case .item(let target):
            let source = sources[0]
            let name = target.lastPathComponent
            let parent = target.deletingLastPathComponent()
            if move, parent.standardizedFileURL == source.deletingLastPathComponent().standardizedFileURL {
                let existing = probe(target)
                if existing == nil || existing?.identity == probe(source)?.identity {
                    return .rename(.local(source), to: name)
                }
            }
            let newName = name == source.lastPathComponent ? nil : name
            return move
                ? .move([.local(source)], to: .local(parent), named: newName)
                : .copy([.local(source)], to: .local(parent), named: newName)
        }
    }

    /// The text initially selected when editing `name` in place: the base name for files, all of it for folders.
    public static func editableNameRange(_ name: String, isDirectory: Bool) -> NSRange {
        let full = (name as NSString).length
        guard !isDirectory else { return NSRange(location: 0, length: full) }
        let base = (name as NSString).deletingPathExtension
        return NSRange(location: 0, length: base.isEmpty ? full : (base as NSString).length)
    }
}
