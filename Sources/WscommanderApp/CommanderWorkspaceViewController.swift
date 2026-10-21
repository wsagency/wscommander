import AppKit

@MainActor
class AppearanceAwareBackgroundView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override var isOpaque: Bool { true }

    override func updateLayer() {
        super.updateLayer()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
    }
}

@MainActor
final class CommanderWorkspaceViewController: NSViewController, NSSplitViewDelegate {
    let splitController: NSSplitViewController
    private let functionBar: NSStackView
    private let commandLineBar: CommandLineBarViewController
    private let buttonBar: UserCommandBarViewController
    private let contentStack = NSStackView()
    private let rootStack = NSStackView()
    private let outputSplit = NSSplitView()
    private let outputDrawer: NSView

    init(splitController: NSSplitViewController, functionBar: NSStackView,
         commandLineBar: CommandLineBarViewController, buttonBar: UserCommandBarViewController) {
        self.splitController = splitController
        self.functionBar = functionBar
        self.commandLineBar = commandLineBar
        self.buttonBar = buttonBar
        self.outputDrawer = commandLineBar.outputDrawerView
        super.init(nibName: nil, bundle: nil)
        addChild(splitController)
        addChild(commandLineBar)
        addChild(buttonBar)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func loadView() {
        let root = AppearanceAwareBackgroundView()
        contentStack.orientation = .vertical
        contentStack.alignment = .width
        contentStack.distribution = .fill
        contentStack.spacing = 0
        contentStack.autoresizingMask = [.width, .height]
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        commandLineBar.view.setContentHuggingPriority(.required, for: .vertical)
        commandLineBar.view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        splitController.view.setContentHuggingPriority(.defaultLow, for: .vertical)
        splitController.view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        outputSplit.isVertical = false
        outputSplit.dividerStyle = .thin
        outputSplit.delegate = self
        outputSplit.translatesAutoresizingMaskIntoConstraints = false
        outputSplit.setContentHuggingPriority(.defaultLow, for: .vertical)
        rootStack.orientation = .vertical
        rootStack.alignment = .width
        rootStack.distribution = .fill
        rootStack.spacing = 0
        rootStack.addArrangedSubview(contentStack)
        rootStack.addArrangedSubview(functionBar)
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            rootStack.topAnchor.constraint(equalTo: root.topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            contentStack.widthAnchor.constraint(equalTo: root.widthAnchor),
            functionBar.heightAnchor.constraint(equalToConstant: 32),
            functionBar.widthAnchor.constraint(equalTo: root.widthAnchor)
        ])
        contentStack.addArrangedSubview(buttonBar.view)
        contentStack.addArrangedSubview(splitController.view)
        contentStack.addArrangedSubview(commandLineBar.view)
        buttonBar.view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        splitController.view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        commandLineBar.view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        buttonBar.view.heightAnchor.constraint(equalToConstant: 32).isActive = true
        commandLineBar.view.heightAnchor.constraint(equalToConstant: 32).isActive = true
        outputDrawer.isHidden = true
        outputDrawer.setContentHuggingPriority(.required, for: .vertical)
        view = root
        commandLineBar.onOutputVisibilityChange = { [weak self] visible in
            self?.setOutputDrawerVisible(visible)
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        setOutputDrawerVisible(commandLineBar.isOutputDrawerVisible)
    }

    func setButtonBarVisible(_ visible: Bool) { buttonBar.view.isHidden = !visible }
    func setOutputDrawerVisible(_ visible: Bool) {
        guard isViewLoaded else { return }
        if visible {
            if !rootStack.arrangedSubviews.contains(where: { $0 === outputSplit }) {
                rootStack.removeArrangedSubview(contentStack)
                contentStack.removeFromSuperview()
                outputSplit.addSubview(contentStack)
                outputSplit.addSubview(outputDrawer)
                rootStack.insertArrangedSubview(outputSplit, at: 0)
            }
            outputDrawer.isHidden = false
            view.layoutSubtreeIfNeeded()
            let height = outputSplit.bounds.height
            if height >= 320 {
                let drawerHeight = min(150, max(100, height * 0.25))
                outputSplit.setPosition(height - drawerHeight, ofDividerAt: 0)
            }
        } else if rootStack.arrangedSubviews.contains(where: { $0 === outputSplit }) {
            outputDrawer.isHidden = true
            outputDrawer.removeFromSuperview()
            contentStack.removeFromSuperview()
            rootStack.removeArrangedSubview(outputSplit)
            outputSplit.removeFromSuperview()
            rootStack.insertArrangedSubview(contentStack, at: 0)
            view.layoutSubtreeIfNeeded()
        }
    }

    func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        guard dividerIndex == 0 else { return proposedPosition }
        guard outputDrawer.superview === splitView else { return splitView.bounds.height }
        return min(max(220, proposedPosition), max(220, splitView.bounds.height - 100))
    }
}
