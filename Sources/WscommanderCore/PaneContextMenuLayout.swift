import Foundation

/// One slot in a pane's right-click menu. Commands refer to built-in registry IDs; `openWith` and
/// `share` are AppKit-populated submenus for local selections.
public enum PaneContextMenuItem: Equatable, Sendable {
    case command(CommandID)
    case openWith
    case share
    case separator
}

/// What a pane's right-click menu acts on: how many files and folders the typed selection holds.
/// Symbolic links count as files; the synthetic `..` parent row is never counted.
public struct PaneContextMenuSelection: Equatable, Sendable {
    public let fileCount: Int
    public let folderCount: Int

    public init(fileCount: Int, folderCount: Int) {
        self.fileCount = fileCount
        self.folderCount = folderCount
    }

    public init(entries: [PaneEntry]) {
        let selected = entries.filter { $0.name != ".." }
        let folders = selected.filter { $0.kind == .directory }.count
        self.init(fileCount: selected.count - folders, folderCount: folders)
    }

    public var totalCount: Int { fileCount + folderCount }
    public var isSingleFile: Bool { fileCount == 1 && folderCount == 0 }
    public var isSingleFolder: Bool { fileCount == 0 && folderCount == 1 }
    public var isMultiple: Bool { totalCount > 1 }
    public var hasFolders: Bool { folderCount > 0 }

    public static let singleFile = Self(fileCount: 1, folderCount: 0)
    public static let singleFolder = Self(fileCount: 0, folderCount: 1)
    public static func files(_ count: Int) -> Self { Self(fileCount: count, folderCount: 0) }
    public static func folders(_ count: Int) -> Self { Self(fileCount: 0, folderCount: count) }
    public static func mixed(files: Int, folders: Int) -> Self { Self(fileCount: files, folderCount: folders) }
}

public enum PaneContextMenuTarget: Equatable, Sendable {
    /// The click landed on an entry; commands act on the pane's typed selection.
    case entries(PaneContextMenuSelection)
    /// The click landed on empty space or the `..` parent row.
    case emptyArea

    public var selection: PaneContextMenuSelection? {
        if case .entries(let selection) = self { return selection }
        return nil
    }
}

/// How a command's label reads for the selection; the AppKit menu localizes each case.
public enum PaneContextMenuTitle: Equatable, Sendable {
    /// The command's usual context-menu label.
    case standard
    /// A label naming how many entries the command acts on, such as "Delete 3 Items".
    case itemCount(Int)
    /// Quick Look's command calculates folder sizes instead of previewing when folders are selected.
    case folderSize
}

/// Builds the ordered pane context menu for a location, hiding items the location cannot support
/// at all. Items that are supported but currently unavailable stay visible and are disabled by
/// the normal menu-validation path.
public enum PaneContextMenuLayout {
    static let entryItems: [PaneContextMenuItem] = [
        .command("pane.open"), .openWith, .separator,
        .command("file.inspect"), .command("file.openAsText"), .command("file.edit"), .command("file.forceEditAsText"),
        .command("view.quickLook"), .separator,
        .command("file.copy"), .command("file.move"), .command("file.rename"), .command("file.batchRename"),
        .command("file.trash"), .separator,
        .command("archive.pack"), .separator,
        .command("mark.copyPaths"), .command("file.revealFinder"), .share, .separator,
        .command("file.createFolder")
    ]
    static let emptyAreaItems: [PaneContextMenuItem] = [
        .command("file.createFolder"), .command("file.pasteClipboard"), .separator,
        .command("navigation.refresh"), .command("view.toggleHiddenFiles")
    ]
    /// Commands whose handlers only act on local items even though their registry availability is broader.
    static let localOnlyCommands: Set<CommandID> = ["mark.copyPaths", "view.quickLook"]
    /// Paste writes into the pane and Move removes items from it, so both need a writable location;
    /// Batch Rename needs the same rename capability as Rename.
    /// Rename, Delete, and New Folder are already gated by their registry capability rules.
    static let requiredCapabilities: [CommandID: PaneCapabilities] = [
        "file.pasteClipboard": .write, "file.move": .write, "file.batchRename": .rename
    ]

    public static func items(for target: PaneContextMenuTarget, locationKind: PaneLocationKind,
                             capabilities: PaneCapabilities,
                             availability: (CommandID) -> CommandAvailability?) -> [PaneContextMenuItem] {
        let selection = target.selection
        let template = selection == nil ? emptyAreaItems : entryItems
        let visible = template.filter { item in
            if let selection, isHidden(item, for: selection) { return false }
            switch item {
            case .separator: return true
            case .openWith, .share: return locationKind == .local
            case .command(let id):
                if localOnlyCommands.contains(id), locationKind != .local { return false }
                if let required = requiredCapabilities[id], !required.isSubset(of: capabilities) { return false }
                guard let rule = availability(id) else { return false }
                return !isUnsupported(rule, locationKind: locationKind, capabilities: capabilities)
            }
        }
        var result: [PaneContextMenuItem] = []
        for item in visible {
            if item == .separator, result.isEmpty || result.last == .separator { continue }
            result.append(item)
        }
        if result.last == .separator { result.removeLast() }
        return result
    }

    /// The selection rules: View File and Edit act on exactly one file, Open With needs a files-only
    /// selection, and several entries are renamed through Batch Rename instead of single-item Rename.
    static func isHidden(_ item: PaneContextMenuItem, for selection: PaneContextMenuSelection) -> Bool {
        switch item {
        case .command("file.inspect"), .command("file.openAsText"), .command("file.edit"), .command("file.forceEditAsText"): return !selection.isSingleFile
        case .openWith: return selection.hasFolders || selection.fileCount == 0
        case .command("file.rename"): return selection.isMultiple
        case .command("file.batchRename"): return !selection.isMultiple
        default: return false
        }
    }

    /// Commands whose label names the item count when they act on several entries.
    static let countedCommands: Set<CommandID> = ["file.trash", "archive.pack", "mark.copyPaths"]

    public static func title(for id: CommandID, target: PaneContextMenuTarget) -> PaneContextMenuTitle {
        guard let selection = target.selection else { return .standard }
        if id == "view.quickLook", selection.hasFolders { return .folderSize }
        if selection.isMultiple, countedCommands.contains(id) { return .itemCount(selection.totalCount) }
        return .standard
    }

    /// True when the location kind or capabilities rule a command out regardless of selection.
    static func isUnsupported(_ rule: CommandAvailability, locationKind: PaneLocationKind,
                              capabilities: PaneCapabilities) -> Bool {
        switch rule {
        case .editableSelection:
            return !rule.evaluate(.init(locationKind: locationKind, capabilities: capabilities, selectionCount: 1)).isAvailable
        case .localPane, .localSelection, .localBothPanes: return locationKind != .local
        case .requiresPaneCapabilities(let required): return !required.isSubset(of: capabilities)
        case .always, .selection, .ubiquitousSelection, .localOtherPane: return false
        }
    }
}
