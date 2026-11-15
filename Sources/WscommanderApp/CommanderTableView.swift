import AppKit

@MainActor
final class CommanderTableView: NSTableView {
    var onActivate: (() -> Void)?
    var onSwitchPane: (() -> Void)?
    var onRouteCommand: ((NSEvent) -> Bool)?
    var onQuickSearch: ((NSEvent) -> Bool)?
    var onPaneNavigation: ((NSEvent) -> Bool)?
    var onContextMenu: ((Int?) -> NSMenu?)?
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) {
        onActivate?()
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        return onContextMenu?(row >= 0 ? row : nil) ?? super.menu(for: event)
    }

    override func keyDown(with event: NSEvent) {
        onActivate?()
        if event.keyCode == 48, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            onSwitchPane?()
            return
        }
        if (event.keyCode == 51 || event.keyCode == 53 || event.keyCode == 49), onQuickSearch?(event) == true { return }
        if onRouteCommand?(event) == true { return }
        if onPaneNavigation?(event) == true { return }
        if onQuickSearch?(event) == true { return }
        super.keyDown(with: event)
    }
}
