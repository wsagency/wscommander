import Foundation

/// One slot in a pane's right-click menu. Commands refer to built-in registry IDs; `openWith` and
/// `share` are AppKit-populated submenus for local selections.
public enum PaneContextMenuItem: Equatable, Sendable {
    case command(CommandID)
    case openWith
    case share
    case separator
}

public enum PaneContextMenuTarget: Equatable, Sendable {
    /// The click landed on an entry; commands act on the pane's typed selection.
    case entries
    /// The click landed on empty space or the `..` parent row.
    case emptyArea
}

/// Builds the ordered pane context menu for a location, hiding items the location cannot support
/// at all. Items that are supported but currently unavailable stay visible and are disabled by
/// the normal menu-validation path.
public enum PaneContextMenuLayout {
    static let entryItems: [PaneContextMenuItem] = [
        .command("pane.open"), .openWith, .separator,
        .command("file.inspect"), .command("file.edit"), .command("view.quickLook"), .separator,
        .command("file.copy"), .command("file.move"), .command("file.rename"), .command("file.trash"), .separator,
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
    /// Paste writes into the pane and Move removes items from it, so both need a writable location.
    /// Rename, Delete, and New Folder are already gated by their registry capability rules.
    static let writeCommands: Set<CommandID> = ["file.pasteClipboard", "file.move"]

    public static func items(for target: PaneContextMenuTarget, locationKind: PaneLocationKind,
                             capabilities: PaneCapabilities,
                             availability: (CommandID) -> CommandAvailability?) -> [PaneContextMenuItem] {
        let template = target == .entries ? entryItems : emptyAreaItems
        let visible = template.filter { item in
            switch item {
            case .separator: return true
            case .openWith, .share: return locationKind == .local
            case .command(let id):
                if localOnlyCommands.contains(id), locationKind != .local { return false }
                if writeCommands.contains(id), !capabilities.contains(.write) { return false }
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

    /// True when the location kind or capabilities rule a command out regardless of selection.
    static func isUnsupported(_ rule: CommandAvailability, locationKind: PaneLocationKind,
                              capabilities: PaneCapabilities) -> Bool {
        switch rule {
        case .localPane, .localSelection, .localBothPanes: return locationKind != .local
        case .requiresPaneCapabilities(let required): return !required.isSubset(of: capabilities)
        case .always, .selection, .ubiquitousSelection, .localOtherPane: return false
        }
    }
}
