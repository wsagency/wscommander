import AppKit
import WscommanderCore

@MainActor
final class CommanderTableView: NSTableView {
    var onActivate: (() -> Void)?
    var onSwitchPane: (() -> Void)?
    var onRouteCommand: ((NSEvent) -> Bool)?
    var onQuickSearch: ((NSEvent) -> Bool)?
    var onPaneNavigation: ((NSEvent) -> Bool)?
    var onArrowNavigation: ((UInt16, NSEvent.ModifierFlags) -> Bool)?
    var onCanDragRow: ((Int) -> Bool)?
    var onPlainClickRow: ((Int) -> Void)?
    var onClearMarks: (() -> Void)?
    var onBeginCommandOrSpaceDrag: ((Int) -> Bool)?
    var onUpdateCommandOrSpaceDrag: ((Int) -> Void)?
    var onBeginShiftDrag: ((Int) -> Bool)?
    var onUpdateShiftDrag: ((Int) -> Void)?
    var onBeginMarquee: ((MarqueeSelectionMode) -> Void)?
    var onUpdateMarquee: ((IndexSet, Int?, MarqueeSelectionMode) -> Void)?
    var onCancelDragSelection: (() -> Void)?
    var onEndDragMark: (() -> Void)?
    var onContextMenu: ((Int?) -> NSMenu?)?

    var marqueeAccentColor: NSColor = .controlAccentColor {
        didSet { marqueeOverlay.accentColor = marqueeAccentColor }
    }
    var isMarqueeOverlayVisible: Bool { !marqueeOverlay.isHidden }
    var marqueeOverlayFrame: NSRect { marqueeOverlay.frame }

    private let marqueeOverlay = MarqueeSelectionOverlayView(frame: .zero)
    private var isSpaceHeld = false
    private var spaceUsedForDrag = false
    private var pendingSpaceEvent: NSEvent?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureMarqueeOverlay()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureMarqueeOverlay()
    }

    private func configureMarqueeOverlay() {
        marqueeOverlay.isHidden = true
        addSubview(marqueeOverlay)
    }

    override var acceptsFirstResponder: Bool { true }

    override func resignFirstResponder() -> Bool {
        isSpaceHeld = false
        spaceUsedForDrag = false
        pendingSpaceEvent = nil
        return super.resignFirstResponder()
    }

    func isPointOnFileContent(_ point: NSPoint, row: Int) -> Bool {
        guard row >= 0, row < numberOfRows else { return false }
        let columnIndex = column(at: point)
        guard columnIndex >= 0,
              tableColumns.indices.contains(columnIndex),
              tableColumns[columnIndex].identifier.rawValue == "name",
              let cell = view(atColumn: columnIndex, row: row, makeIfNecessary: false) as? NSTableCellView else {
            return false
        }

        var contentRect: NSRect?
        if let imageView = cell.imageView, !imageView.isHidden, imageView.image != nil {
            let iconRect = convert(imageView.bounds, from: imageView)
            if iconRect.width > 0 {
                contentRect = iconRect
            }
        }
        if let textField = cell.textField, !textField.isHidden, !textField.stringValue.isEmpty {
            let textRect = convert(textField.bounds, from: textField)
            let measured = textField.cell?.cellSize(
                forBounds: NSRect(x: 0, y: 0, width: .greatestFiniteMagnitude, height: max(1, textRect.height))
            ).width ?? textField.intrinsicContentSize.width
            let renderedWidth = min(textRect.width, max(0, ceil(measured)))
            if renderedWidth > 0 {
                let renderedRect = NSRect(x: textRect.minX, y: textRect.minY, width: renderedWidth, height: textRect.height)
                contentRect = contentRect.map { $0.union(renderedRect) } ?? renderedRect
            }
        }

        guard let boundsRect = contentRect else { return false }
        return point.x >= boundsRect.minX && point.x <= boundsRect.maxX + 6
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        if window?.firstResponder !== self {
            window?.makeFirstResponder(self)
        }
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if modifiers.contains(.control) {
            super.mouseDown(with: event)
            return
        }

        if isSpaceHeld, clickedRow >= 0 {
            spaceUsedForDrag = true
            pendingSpaceEvent = nil
            if onBeginCommandOrSpaceDrag?(clickedRow) == true {
                trackRowRangeDrag(startingEvent: event, initialRow: clickedRow) { [weak self] hoveredRow in
                    self?.onUpdateCommandOrSpaceDrag?(hoveredRow)
                }
                return
            }
        }

        if modifiers.contains(.command) {
            if clickedRow >= 0 {
                if onBeginCommandOrSpaceDrag?(clickedRow) == true {
                    trackRowRangeDrag(startingEvent: event, initialRow: clickedRow) { [weak self] hoveredRow in
                        self?.onUpdateCommandOrSpaceDrag?(hoveredRow)
                    }
                    return
                }
            } else {
                trackMarqueeDrag(startingEvent: event, origin: point, mode: .toggle, clickedRow: nil)
                return
            }
        }

        if modifiers.contains(.shift) {
            if clickedRow >= 0 {
                if onBeginShiftDrag?(clickedRow) == true {
                    trackRowRangeDrag(startingEvent: event, initialRow: clickedRow) { [weak self] hoveredRow in
                        self?.onUpdateShiftDrag?(hoveredRow)
                    }
                    return
                }
            } else {
                trackMarqueeDrag(startingEvent: event, origin: point, mode: .extend, clickedRow: nil)
                return
            }
        }

        if event.clickCount >= 2 {
            super.mouseDown(with: event)
            return
        }

        if clickedRow < 0 {
            trackMarqueeDrag(startingEvent: event, origin: point, mode: .replace, clickedRow: nil)
            return
        }

        let canDragItem = (onCanDragRow?(clickedRow) ?? true) && isPointOnFileContent(point, row: clickedRow)
        if !canDragItem {
            trackMarqueeDrag(startingEvent: event, origin: point, mode: .replace, clickedRow: clickedRow)
            return
        }

        super.mouseDown(with: event)
    }

    private func trackRowRangeDrag(startingEvent: NSEvent, initialRow: Int, onUpdateRow: (Int) -> Void) {
        var lastRow = initialRow
        var lastEvent = startingEvent
        var cancelled = false

        while true {
            let currentPoint = convert(lastEvent.locationInWindow, from: nil)
            let outsideVisible = !visibleRect.contains(currentPoint)
            let deadline = outsideVisible ? Date(timeIntervalSinceNow: 0.03) : .distantFuture
            guard let nextEvent = window?.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp, .keyDown],
                until: deadline,
                inMode: .eventTracking,
                dequeue: true
            ) else {
                if lastEvent.timestamp == 0 || (NSEvent.pressedMouseButtons & 1) == 0 {
                    break
                }
                autoscroll(with: lastEvent)
                if let hoveredRow = clampedHoveredRow(for: lastEvent), hoveredRow != lastRow {
                    lastRow = hoveredRow
                    onUpdateRow(hoveredRow)
                }
                continue
            }

            if nextEvent.type == .leftMouseUp {
                break
            }
            if nextEvent.type == .keyDown {
                if nextEvent.keyCode == 53 {
                    cancelled = true
                    break
                }
                continue
            }

            lastEvent = nextEvent
            autoscroll(with: nextEvent)
            if let hoveredRow = clampedHoveredRow(for: nextEvent), hoveredRow != lastRow {
                lastRow = hoveredRow
                onUpdateRow(hoveredRow)
            }
        }

        if cancelled {
            onCancelDragSelection?()
        } else {
            onEndDragMark?()
        }
    }

    private func clampedHoveredRow(for event: NSEvent) -> Int? {
        guard numberOfRows > 0 else { return nil }
        let dragPoint = convert(event.locationInWindow, from: nil)
        let clampedX = min(max(dragPoint.x, bounds.minX + 2), max(bounds.minX + 2, bounds.maxX - 2))
        let clampedY = min(max(dragPoint.y, bounds.minY + 1), max(bounds.minY + 1, bounds.maxY - 1))
        let hoveredRow = row(at: NSPoint(x: clampedX, y: clampedY))
        return hoveredRow >= 0 ? hoveredRow : nil
    }

    private func trackMarqueeDrag(startingEvent: NSEvent, origin: NSPoint, mode: MarqueeSelectionMode, clickedRow: Int?) {
        var startedMarquee = false
        var cancelled = false
        var lastEvent = startingEvent

        func updateMarqueeGeometry(using event: NSEvent) {
            let currentPoint = convert(event.locationInWindow, from: nil)
            if !startedMarquee {
                guard hypot(currentPoint.x - origin.x, currentPoint.y - origin.y) >= 4 else { return }
                startedMarquee = true
                onBeginMarquee?(mode)
            }

            let clamped = NSPoint(
                x: min(max(currentPoint.x, bounds.minX), bounds.maxX),
                y: min(max(currentPoint.y, bounds.minY), bounds.maxY)
            )
            let rawRect = NSRect(
                x: min(origin.x, clamped.x),
                y: min(origin.y, clamped.y),
                width: abs(clamped.x - origin.x),
                height: abs(clamped.y - origin.y)
            )
            if subviews.last !== marqueeOverlay {
                addSubview(marqueeOverlay, positioned: .above, relativeTo: nil)
            }
            marqueeOverlay.frame = rawRect
            marqueeOverlay.isHidden = false

            let hitRect = NSRect(
                x: rawRect.minX,
                y: rawRect.minY,
                width: max(1, rawRect.width),
                height: max(1, rawRect.height)
            )
            let rowRange = rows(in: hitRect)
            let indexes = rowRange.length > 0
                ? IndexSet(integersIn: rowRange.location..<(rowRange.location + rowRange.length))
                : IndexSet()
            let cursorRow = indexes.isEmpty ? nil : (clamped.y >= origin.y ? indexes.last : indexes.first)
            onUpdateMarquee?(indexes, cursorRow, mode)
        }

        while true {
            let currentPoint = convert(lastEvent.locationInWindow, from: nil)
            let outsideVisible = startedMarquee && !visibleRect.contains(currentPoint)
            let deadline = outsideVisible ? Date(timeIntervalSinceNow: 0.03) : .distantFuture
            guard let nextEvent = window?.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp, .keyDown],
                until: deadline,
                inMode: .eventTracking,
                dequeue: true
            ) else {
                if lastEvent.timestamp == 0 || (NSEvent.pressedMouseButtons & 1) == 0 {
                    break
                }
                autoscroll(with: lastEvent)
                updateMarqueeGeometry(using: lastEvent)
                continue
            }

            if nextEvent.type == .leftMouseUp {
                break
            }
            if nextEvent.type == .keyDown {
                if nextEvent.keyCode == 53 {
                    cancelled = true
                    break
                }
                continue
            }

            lastEvent = nextEvent
            if startedMarquee {
                autoscroll(with: nextEvent)
            }
            updateMarqueeGeometry(using: nextEvent)
        }

        marqueeOverlay.isHidden = true
        marqueeOverlay.frame = .zero

        if cancelled {
            onCancelDragSelection?()
            return
        }

        if startedMarquee {
            onEndDragMark?()
        } else if mode == .replace {
            if let clickedRow, clickedRow >= 0 {
                onPlainClickRow?(clickedRow)
            } else {
                onClearMarks?()
            }
        }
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

@MainActor
private final class MarqueeSelectionOverlayView: NSView {
    var accentColor: NSColor = .controlAccentColor {
        didSet { needsDisplay = true }
    }

    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = accentColor.withAlphaComponent(0.16).cgColor
            layer?.borderColor = accentColor.withAlphaComponent(0.75).cgColor
            layer?.borderWidth = 1
            layer?.cornerRadius = 2
        }
    }
}
