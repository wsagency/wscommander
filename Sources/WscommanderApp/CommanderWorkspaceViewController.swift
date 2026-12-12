import AppKit
import WscommanderCore

@MainActor
class AppearanceAwareBackgroundView: NSView {
    var background: NSColor = .windowBackgroundColor {
        didSet { needsDisplay = true }
    }
    override var wantsUpdateLayer: Bool { true }
    override var isOpaque: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        super.updateLayer()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = background.cgColor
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
    private let functionBarHost = NSView()
    private var functionBarHeight: NSLayoutConstraint!
    private var commandLineHeight: NSLayoutConstraint!
    private var functionBarLayout: [NSLayoutConstraint] = []
    private var functionBarMaterial: NSView?
    private var appliedTheme: WorkspaceTheme?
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
        root.wantsLayer = true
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
        rootStack.addArrangedSubview(functionBarHost)
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(rootStack)
        functionBarHeight = functionBarHost.heightAnchor.constraint(equalToConstant: 32)
        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            rootStack.topAnchor.constraint(equalTo: root.topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            contentStack.widthAnchor.constraint(equalTo: root.widthAnchor),
            functionBarHeight,
            functionBarHost.widthAnchor.constraint(equalTo: root.widthAnchor)
        ])
        contentStack.addArrangedSubview(buttonBar.view)
        contentStack.addArrangedSubview(splitController.view)
        contentStack.addArrangedSubview(commandLineBar.view)
        buttonBar.view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        splitController.view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        commandLineBar.view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        buttonBar.view.heightAnchor.constraint(equalToConstant: 32).isActive = true
        commandLineHeight = commandLineBar.view.heightAnchor.constraint(equalToConstant: 32)
        commandLineHeight.isActive = true
        outputDrawer.isHidden = true
        outputDrawer.setContentHuggingPriority(.required, for: .vertical)
        view = root
        applyTheme(WorkspaceAppearance())
        commandLineBar.onOutputVisibilityChange = { [weak self] visible in
            self?.setOutputDrawerVisible(visible)
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        setOutputDrawerVisible(commandLineBar.isOutputDrawerVisible)
    }

    func applyTheme(_ appearance: WorkspaceAppearance) {
        guard isViewLoaded else { return }
        (view as? AppearanceAwareBackgroundView)?.background = appearance.palette.chrome ?? .windowBackgroundColor
        let theme = appearance.theme
        if let appliedTheme, appliedTheme.usesNativeStyle == theme.usesNativeStyle, appliedTheme.usesGlass == theme.usesGlass {
            return
        }
        appliedTheme = theme
        let window = view.window
        let focusedButton = window?.firstResponder as? NSButton
        let restoreFocus = focusedButton?.isDescendant(of: functionBar) == true
        NSLayoutConstraint.deactivate(functionBarLayout)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = functionBarMaterial as? NSGlassEffectView {
            glass.contentView = nil
        }
        #endif
        functionBar.removeFromSuperview()
        functionBarMaterial?.removeFromSuperview()
        functionBarMaterial = nil
        for case let button as NSButton in functionBar.arrangedSubviews {
            button.bezelStyle = theme.usesNativeStyle ? .accessoryBarAction : .rounded
        }
        functionBarHeight.constant = theme.usesGlass ? 50 : (theme.usesNativeStyle ? 42 : 32)
        functionBar.translatesAutoresizingMaskIntoConstraints = false
        if theme.usesGlass {
            let material = makeGlassBar(content: functionBar)
            material.setAccessibilityIdentifier("workspace-glass-controls")
            material.translatesAutoresizingMaskIntoConstraints = false
            functionBarHost.addSubview(material)
            functionBarMaterial = material
            functionBarLayout = [
                material.leadingAnchor.constraint(equalTo: functionBarHost.leadingAnchor, constant: 12),
                material.trailingAnchor.constraint(equalTo: functionBarHost.trailingAnchor, constant: -12),
                material.topAnchor.constraint(equalTo: functionBarHost.topAnchor, constant: 3),
                material.bottomAnchor.constraint(equalTo: functionBarHost.bottomAnchor, constant: -6),
                functionBar.leadingAnchor.constraint(equalTo: material.leadingAnchor, constant: 8),
                functionBar.trailingAnchor.constraint(equalTo: material.trailingAnchor, constant: -8),
                functionBar.topAnchor.constraint(equalTo: material.topAnchor),
                functionBar.bottomAnchor.constraint(equalTo: material.bottomAnchor)
            ]
        } else {
            let margin: CGFloat = theme.usesNativeStyle ? 12 : 0
            functionBarHost.addSubview(functionBar)
            functionBarLayout = [
                functionBar.leadingAnchor.constraint(equalTo: functionBarHost.leadingAnchor, constant: margin),
                functionBar.trailingAnchor.constraint(equalTo: functionBarHost.trailingAnchor, constant: -margin),
                functionBar.topAnchor.constraint(equalTo: functionBarHost.topAnchor),
                functionBar.bottomAnchor.constraint(equalTo: functionBarHost.bottomAnchor)
            ]
        }
        NSLayoutConstraint.activate(functionBarLayout)
        if restoreFocus { window?.makeFirstResponder(focusedButton) }
    }

    private func makeGlassBar(content: NSView) -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 20
            glass.style = .regular
            glass.contentView = content
            #if compiler(>=6.4)
            if #available(macOS 27.0, *) { glass.effectIsInteractive = true }
            #endif
            return glass
        }
        #endif
        let material = NSVisualEffectView()
        material.material = .titlebar
        material.blendingMode = .withinWindow
        material.wantsLayer = true
        material.layer?.cornerRadius = 14
        material.layer?.masksToBounds = true
        material.addSubview(content)
        return material
    }

    func installAutomationHUD(_ bar: NSView) {
        rootStack.insertArrangedSubview(bar, at: 1)
    }

    func setButtonBarVisible(_ visible: Bool) { buttonBar.view.isHidden = !visible }
    func setFunctionBarVisible(_ visible: Bool) { functionBarHost.isHidden = !visible }
    func setCommandLineVisible(_ visible: Bool) { commandLineBar.view.isHidden = !visible }

    func applyChromeSettings(_ panels: PanelSettings) {
        guard isViewLoaded else { return }
        let uiTypography = UITypography(panels)
        let baseFunctionHeight: CGFloat = switch panels.functionBarSize {
        case .compact: 26
        case .regular: 32
        case .large: 38
        }
        let uiLineHeight = ceil(uiTypography.regular.ascender - uiTypography.regular.descender + 16)
        functionBarHeight?.constant = max(baseFunctionHeight, uiLineHeight)
        let cmdHeight = max(30, ceil(uiTypography.mono.ascender - uiTypography.mono.descender + 14))
        commandLineHeight?.constant = cmdHeight
        commandLineBar.applyTypography(uiTypography, barHeight: cmdHeight)
    }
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
