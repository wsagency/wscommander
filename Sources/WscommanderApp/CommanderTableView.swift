import AppKit

@MainActor
final class CommanderTableView: NSTableView {
    var onActivate: (() -> Void)?
    var onSwitchPane: (() -> Void)?
    var onOpen: (() -> Void)?
    var onGoUp: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onCopy: (() -> Void)?
    var onMove: (() -> Void)?
    var onRename: (() -> Void)?
    var onCreateFolder: (() -> Void)?
    var onTrash: (() -> Void)?
    var onQuickLook: (() -> Void)?
    var onEdit: (() -> Void)?
    var onCreateTextFile: (() -> Void)?
    var onSelectGroup: (() -> Void)?
    var onUnselectGroup: (() -> Void)?
    var onInvertSelection: (() -> Void)?
    var onMarkCurrent: (() -> Void)?
    var onInspect: (() -> Void)?
    var onPack: (() -> Void)?
    var onUnpack: (() -> Void)?
    var onClipboardCopy: (() -> Void)?
    var onClipboardCut: (() -> Void)?
    var onClipboardPaste: ((Bool) -> Void)?
    var onOpenInNewTab: ((Bool) -> Void)?
    var onCancelBranch: (() -> Bool)?
    var onCloseTab: (() -> Void)?
    override func mouseDown(with event: NSEvent) {
        onActivate?()
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        onActivate?()
        let command = event.modifierFlags.contains(.command)
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        if event.keyCode == 53, onCancelBranch?() == true { return }
        if event.keyCode == 48 { onSwitchPane?(); return }
        if event.keyCode == 49 { onQuickLook?(); return }
        if event.keyCode == 36 || event.keyCode == 76 { onOpen?(); return }
        if event.keyCode == 114 { onMarkCurrent?(); return }
        if event.keyCode == 51, command { onTrash?(); return }
        if event.keyCode == 51 { onGoUp?(); return }
        if modifiers.contains(.control), event.keyCode == 126 {
            onOpenInNewTab?(modifiers.contains(.shift)); return
        }
        if modifiers == [.command], event.charactersIgnoringModifiers?.lowercased() == "c" { onClipboardCopy?(); return }
        if modifiers == [.command], event.charactersIgnoringModifiers?.lowercased() == "x" { onClipboardCut?(); return }
        if modifiers == [.command], event.charactersIgnoringModifiers?.lowercased() == "v" { onClipboardPaste?(false); return }
        if modifiers == [.command, .option], event.charactersIgnoringModifiers?.lowercased() == "v" { onClipboardPaste?(true); return }
        if command, event.keyCode == 126 { onGoUp?(); return }
        if command, event.charactersIgnoringModifiers == "=" { onSelectGroup?(); return }
        if command, event.charactersIgnoringModifiers == "-" { onUnselectGroup?(); return }
        if event.keyCode == 69 { onSelectGroup?(); return }
        if event.keyCode == 78 { onUnselectGroup?(); return }
        if event.keyCode == 67 { onInvertSelection?(); return }
        if event.keyCode == 118 {
            if event.modifierFlags.contains(.option) { NSApplication.shared.terminate(nil) }
            else if event.modifierFlags.contains(.shift) { onCreateTextFile?() }
            else { onEdit?() }
            return
        }
        switch event.keyCode {
        case 120: onRename?()       // F2
        case 96:
            if event.modifierFlags.contains(.option) { onPack?() } else { onCopy?() }
        case 97: onMove?()          // F6
        case 98: onCreateFolder?()  // F7
        case 99: onInspect?()       // F3
        case 100: onTrash?()        // F8
        case 101:
            if event.modifierFlags.contains(.option) { onUnpack?() } else { super.keyDown(with: event) }
        default: super.keyDown(with: event)
        }
    }
}
