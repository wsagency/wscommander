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
    var onInspect: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let command = event.modifierFlags.contains(.command)
        if event.keyCode == 48 { onSwitchPane?(); return }
        if event.keyCode == 49 { onQuickLook?(); return }
        if event.keyCode == 36 || event.keyCode == 76 { onOpen?(); return }
        if event.keyCode == 51, command { onTrash?(); return }
        if event.keyCode == 51 { onGoUp?(); return }
        if command, event.keyCode == 126 { onGoUp?(); return }
        if command, event.charactersIgnoringModifiers?.lowercased() == "r" { onRefresh?(); return }
        switch event.keyCode {
        case 120: onRename?()       // F2
        case 96: onCopy?()          // F5
        case 97: onMove?()          // F6
        case 98: onCreateFolder?()  // F7
        case 99: onInspect?()   // F3
        case 100: onTrash?()        // F8
        default: super.keyDown(with: event)
        }
    }
}
