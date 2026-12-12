import AppKit
import WscommanderCore

@MainActor
final class PaneTabStripAdapter: NSObject {
    let view: NSView
    var onCreateTab: (() -> Void)?
    var onCloseActiveTab: (() -> Void)?
    var onSelectTab: ((Int) -> Void)?
    var onCloseTab: ((Int) -> Void)?
    var onReorderTab: ((Int, Int) -> Void)?

    private let tabStrip: PaneTabStripView
    private let addButton: NSButton
    private let closeButton: NSButton
    private var tabButtons: [PaneTabButton] = []
    private var activeIndex = -1
    private let paneID: String
    private var theme: WorkspaceTheme = .original

    init(paneID: String) {
        self.paneID = paneID
        let tabStrip = PaneTabStripView()
        self.tabStrip = tabStrip
        view = tabStrip
        let spacer = NSView()
        spacer.identifier = NSUserInterfaceItemIdentifier("tabSpacer")
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tabStrip.addArrangedSubview(spacer)
        let addButton = NSButton(title: String(localized: "+"), target: nil, action: nil)
        self.addButton = addButton
        addButton.bezelStyle = .texturedRounded
        addButton.setAccessibilityLabel(String(localized: "New Tab"))
        addButton.setAccessibilityHelp(String(localized: "Opens a new tab"))
        addButton.setAccessibilityIdentifier("pane-\(paneID)-new-tab")
        tabStrip.addArrangedSubview(addButton)
        closeButton = NSButton(title: String(localized: "×"), target: nil, action: nil)
        closeButton.bezelStyle = .texturedRounded
        closeButton.setAccessibilityLabel(String(localized: "Close Tab"))
        closeButton.setAccessibilityHelp(String(localized: "Closes the active tab"))
        closeButton.setAccessibilityIdentifier("pane-\(paneID)-close-tab")
        tabStrip.addArrangedSubview(closeButton)
        super.init()
        tabStrip.orientation = .horizontal
        tabStrip.distribution = .fill
        tabStrip.spacing = 4
        tabStrip.alignment = .centerY
        tabStrip.setAccessibilityIdentifier("pane-\(paneID)-tabs")
        tabStrip.setAccessibilityLabel(String(localized: paneID == "left" ? "Left pane tabs" : "Right pane tabs"))
        tabStrip.setAccessibilityHelp(String(localized: "Control-Shift-T focuses this tab strip"))
        tabStrip.onDoubleClickEmpty = { [weak self] in self?.onCreateTab?() }
        tabStrip.onReorder = { [weak self] from, to in self?.onReorderTab?(from, to) }
        addButton.target = self
        addButton.action = #selector(createTab(_:))
        closeButton.target = self
        closeButton.action = #selector(closeActiveTab(_:))
    }

    func render(navigations: [PaneNavigation], activeIndex: Int,
                titleOverride: (Int) -> String? = { _ in nil },
                displayString: (PaneLocation) -> String,
                toolTip: ((PaneLocation) -> String)? = nil) {
        self.activeIndex = activeIndex
        for button in tabButtons {
            tabStrip.removeArrangedSubview(button)
            button.removeFromSuperview()
        }
        tabButtons.removeAll(keepingCapacity: true)
        for (index, navigation) in navigations.enumerated() {
            let title = titleOverride(index)
            let path = title ?? displayString(navigation.location)
            let resolvedToolTip = title ?? toolTip?(navigation.location) ?? path
            let button = PaneTabButton(title: title ?? navigation.location.displayTitle,
                                       target: self, action: #selector(selectTab(_:)))
            button.tag = index
            button.bezelStyle = theme.usesNativeStyle ? .accessoryBar : .texturedRounded
            button.setButtonType(.pushOnPushOff)
            button.setContentHuggingPriority(.defaultLow, for: .horizontal)
            button.setContentCompressionResistancePriority(.fittingSizeCompression, for: .horizontal)
            button.cell?.lineBreakMode = .byTruncatingTail
            button.state = index == activeIndex ? .on : .off
            button.onClose = { [weak self] in self?.onCloseTab?(index) }
            button.onReorder = { [weak self] source, point in self?.tabStrip.moveTab(from: source, toward: point) ?? false }
            button.setAccessibilityIdentifier("pane-\(paneID)-tab-\(index)")
            button.setAccessibilityLabel(String.localizedStringWithFormat(
                String(localized: "Tab %1$lld: %2$@"), Int64(index + 1), path
            ))
            button.setAccessibilityValue(String(localized: index == activeIndex ? "Selected" : "Not selected"))
            button.setAccessibilityHelp(resolvedToolTip)
            button.toolTip = resolvedToolTip
            tabStrip.insertArrangedSubview(button, at: index)
            tabButtons.append(button)
        }
        closeButton.isEnabled = navigations.count > 1
    }

    func applyTheme(_ theme: WorkspaceTheme) {
        self.theme = theme
        let actionStyle: NSButton.BezelStyle = theme.usesNativeStyle ? .accessoryBarAction : .texturedRounded
        addButton.bezelStyle = actionStyle
        closeButton.bezelStyle = actionStyle
        for button in tabButtons {
            button.bezelStyle = theme.usesNativeStyle ? .accessoryBar : .texturedRounded
        }
    }

    @objc private func createTab(_ sender: Any?) { onCreateTab?() }
    @objc private func closeActiveTab(_ sender: Any?) { onCloseActiveTab?() }
    @objc private func selectTab(_ sender: NSButton) {
        if sender.tag == activeIndex {
            sender.state = .on
        }
        onSelectTab?(sender.tag)
    }
    func focusActiveTab() {
        guard tabButtons.indices.contains(activeIndex) else { return }
        view.window?.makeFirstResponder(tabButtons[activeIndex])
    }
}

@MainActor
private final class PaneTabStripView: NSStackView {
    var onDoubleClickEmpty: (() -> Void)?
    var onReorder: ((Int, Int) -> Void)?

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount > 1 else { super.mouseDown(with: event); return }
        let point = convert(event.locationInWindow, from: nil)
        let hit = hitTest(point)
        if hit === self || hit?.identifier?.rawValue == "tabSpacer" {
            onDoubleClickEmpty?()
            return
        }
        super.mouseDown(with: event)
    }

    @discardableResult
    func moveTab(from source: Int, toward pointInWindow: NSPoint) -> Bool {
        let point = convert(pointInWindow, from: nil)
        let target = arrangedSubviews.compactMap { $0 as? PaneTabButton }.first { $0.frame.contains(point) }
        guard let target, target.tag != source else { return false }
        onReorder?(source, target.tag)
        return true
    }
}

@MainActor
private final class PaneTabButton: NSButton {
    private static let dragThreshold: CGFloat = 6

    var onClose: (() -> Void)?
    var onReorder: ((Int, NSPoint) -> Bool)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 {
            onClose?()
            return
        }
        super.otherMouseDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 || event.modifierFlags.contains(.option) {
            onClose?()
            return
        }
        let start = event.locationInWindow
        var dragged = false
        isHighlighted = true
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture,
                                          inMode: .eventTracking, dequeue: true) {
            let current = next.locationInWindow
            let local = convert(current, from: nil)
            let releasedInside = bounds.insetBy(dx: -4, dy: -4).contains(local)
            if next.type == .leftMouseDragged {
                if !dragged, hypot(current.x - start.x, current.y - start.y) >= Self.dragThreshold {
                    dragged = true
                }
                isHighlighted = !dragged && releasedInside
            } else {
                isHighlighted = false
                if dragged {
                    let didReorder = onReorder?(tag, current) ?? false
                    if !didReorder && releasedInside {
                        _ = sendAction(action, to: target)
                    }
                } else if releasedInside {
                    _ = sendAction(action, to: target)
                }
                return
            }
        }
        isHighlighted = false
    }
}
extension PaneLocation {
    var displayTitle: String {
        switch self {
        case .local(let url): return url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
        case .archive(let url, let path):
            let component = (path as NSString).lastPathComponent
            return component.isEmpty ? "\(url.lastPathComponent)!/" : "\(url.lastPathComponent)!/\(component)"
        case .remote(let profileID, let path):
            return (path as NSString).lastPathComponent.isEmpty ? profileID : (path as NSString).lastPathComponent
        }
    }
}
