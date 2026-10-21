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
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control, .function])
        if modifiers.isEmpty, event.keyCode == 53, onCancelBranch?() == true { return }
        if modifiers.isEmpty, event.keyCode == 48 { onSwitchPane?(); return }
        if modifiers.isEmpty, event.keyCode == 49 { onQuickLook?(); return }
        if modifiers.isEmpty, event.keyCode == 36 || (modifiers.isEmpty && event.keyCode == 76) {
            onOpen?()
            return
        }
        if modifiers.isEmpty, event.keyCode == 114 { onMarkCurrent?(); return }
        if modifiers == [.command], event.keyCode == 51 { onTrash?(); return }
        if modifiers.isEmpty, event.keyCode == 51 { onGoUp?(); return }
        if modifiers == [.control], event.keyCode == 126 {
            onOpenInNewTab?(false)
            return
        }
        if modifiers == [.control, .shift], event.keyCode == 126 {
            onOpenInNewTab?(true)
            return
        }
        if modifiers == [.command], event.charactersIgnoringModifiers?.lowercased() == "c" { onClipboardCopy?(); return }
        if modifiers == [.command], event.charactersIgnoringModifiers?.lowercased() == "x" { onClipboardCut?(); return }
        if modifiers == [.command], event.charactersIgnoringModifiers?.lowercased() == "v" { onClipboardPaste?(false); return }
        if modifiers == [.command, .option], event.charactersIgnoringModifiers?.lowercased() == "v" { onClipboardPaste?(true); return }
        if modifiers == [.command], event.keyCode == 126 { onGoUp?(); return }
        if modifiers == [.command], event.charactersIgnoringModifiers == "=" { onSelectGroup?(); return }
        if modifiers == [.command], event.charactersIgnoringModifiers == "-" { onUnselectGroup?(); return }
        if modifiers.isEmpty, event.keyCode == 69 { onSelectGroup?(); return }
        if modifiers.isEmpty, event.keyCode == 78 { onUnselectGroup?(); return }
        if modifiers.isEmpty, event.keyCode == 67 { onInvertSelection?(); return }
        if event.keyCode == 118 {
            switch modifiers {
            case []: onEdit?()
            case [.shift]: onCreateTextFile?()
            case [.option]: NSApplication.shared.terminate(nil)
            default: super.keyDown(with: event)
            }
            return
        }
        switch (event.keyCode, modifiers) {
        case (120, []): onRename?()       // F2
        case (96, []): onCopy?()           // F5
        case (96, [.option]): onPack?()
        case (97, []): onMove?()           // F6
        case (98, []): onCreateFolder?()   // F7
        case (99, []): onInspect?()        // F3
        case (100, []): onTrash?()         // F8
        case (101, [.option]): onUnpack?() // F9
        default: super.keyDown(with: event)
        }
    }
}
