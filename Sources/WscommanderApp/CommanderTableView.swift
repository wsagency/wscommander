import AppKit

@MainActor
final class CommanderTableView: NSTableView {
    var onActivate: (() -> Void)?
    var onSwitchPane: (() -> Void)?
    var onRouteCommand: ((NSEvent) -> Bool)?
    var onQuickSearch: ((NSEvent) -> Bool)?
    var onPaneNavigation: ((NSEvent) -> Bool)?
    var onArrowNavigation: ((UInt16, NSEvent.ModifierFlags) -> Bool)?
    var onBeginGutterOrSpaceDrag: ((Int, Bool) -> Bool)?
    var onDragMarkRow: ((Int) -> Void)?
    var onEndDragMark: (() -> Void)?
    var onToggleMarkRow: ((Int) -> Bool)?
    var onShiftSelectToRow: ((Int) -> Bool)?
    var onContextMenu: ((Int?) -> NSMenu?)?

    private var isSpaceHeld = false
    private var spaceUsedForDrag = false
    private var pendingSpaceEvent: NSEvent?

    override var acceptsFirstResponder: Bool { true }
    override func resignFirstResponder() -> Bool {
        isSpaceHeld = false
        spaceUsedForDrag = false
        pendingSpaceEvent = nil
        return super.resignFirstResponder()
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if clickedRow >= 0, (point.x < 28 || isSpaceHeld), !modifiers.contains(.control) {
            if isSpaceHeld {
                spaceUsedForDrag = true
                pendingSpaceEvent = nil
            }
            if onBeginGutterOrSpaceDrag?(clickedRow, isSpaceHeld) == true {
                trackBrushMarkDrag(startingEvent: event, initialRow: clickedRow)
                return
            }
        }
        if clickedRow >= 0, modifiers.contains(.command), onToggleMarkRow?(clickedRow) == true {
            return
        }
        if clickedRow >= 0, modifiers.contains(.shift), onShiftSelectToRow?(clickedRow) == true {
            return
        }
        super.mouseDown(with: event)
    }

    private func trackBrushMarkDrag(startingEvent: NSEvent, initialRow: Int) {
        var lastRow = initialRow
        while true {
            guard let nextEvent = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) else { break }
            if nextEvent.type == .leftMouseUp {
                break
            }
            autoscroll(with: nextEvent)
            let dragPoint = convert(nextEvent.locationInWindow, from: nil)
            let clampedY = min(max(dragPoint.y, bounds.minY + 1), max(bounds.minY + 1, bounds.maxY - 1))
            let hoveredRow = row(at: NSPoint(x: max(2, dragPoint.x), y: clampedY))
            if hoveredRow >= 0, hoveredRow != lastRow {
                let lower = min(lastRow, hoveredRow)
                let upper = max(lastRow, hoveredRow)
                for rowIndex in lower...upper {
                    onDragMarkRow?(rowIndex)
                }
                lastRow = hoveredRow
            }
        }
        onEndDragMark?()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        return onContextMenu?(row >= 0 ? row : nil) ?? super.menu(for: event)
    }

    override func keyDown(with event: NSEvent) {
        onActivate?()
        if event.keyCode == 49, event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            if onQuickSearch?(event) == true { return }
            if event.timestamp == 0 {
                if onRouteCommand?(event) == true { return }
                super.keyDown(with: event)
                return
            }
            if event.isARepeat { return }
            isSpaceHeld = true
            spaceUsedForDrag = false
            pendingSpaceEvent = event
            return
        }
        if event.keyCode == 48, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            onSwitchPane?()
            return
        }
        if (event.keyCode == 51 || event.keyCode == 53), onQuickSearch?(event) == true { return }
        if [125, 126, 115, 119, 116, 121].contains(event.keyCode),
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           onArrowNavigation?(event.keyCode, event.modifierFlags) == true {
            return
        }
        if onRouteCommand?(event) == true { return }
        if onPaneNavigation?(event) == true { return }
        if onQuickSearch?(event) == true { return }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            isSpaceHeld = false
            let pending = pendingSpaceEvent
            pendingSpaceEvent = nil
            let didDrag = spaceUsedForDrag
            spaceUsedForDrag = false
            if !didDrag, let pending {
                if onRouteCommand?(pending) == true { return }
                super.keyDown(with: pending)
            }
            return
        }
        super.keyUp(with: event)
    }
}
