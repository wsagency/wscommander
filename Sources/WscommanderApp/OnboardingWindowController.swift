import AppKit
import WscommanderCore

@MainActor
final class OnboardingWindowController: NSWindowController {
    static let issuesURL = URL(string: "https://github.com/wsagency/wscommander/issues")!

    var statusProvider: () -> FullDiskAccessStatus
    var onOpenSystemSettings: () -> Void
    var onOpenIssues: () -> Void
    var onComplete: (() -> Void)?

    private let contentController: OnboardingViewController

    init(statusProvider: @escaping () -> FullDiskAccessStatus = { FullDiskAccessInspector.checkStatus() },
         onOpenSystemSettings: @escaping () -> Void = { NSWorkspace.shared.open(FullDiskAccessInspector.systemSettingsURL) },
         onOpenIssues: @escaping () -> Void = { NSWorkspace.shared.open(OnboardingWindowController.issuesURL) }) {
        self.statusProvider = statusProvider
        self.onOpenSystemSettings = onOpenSystemSettings
        self.onOpenIssues = onOpenIssues
        self.contentController = OnboardingViewController()
        let panel = NSWindow(contentViewController: contentController)
        panel.title = String(localized: "Welcome to WS Commander", comment: "Onboarding window title.")
        panel.styleMask = [.titled]
        panel.isReleasedWhenClosed = false
        super.init(window: panel)

        contentController.onOpenSystemSettings = { [weak self] in self?.onOpenSystemSettings() }
        contentController.onRecheckStatus = { [weak self] in self?.refreshFullDiskAccessStatus() }
        contentController.onOpenIssues = { [weak self] in self?.onOpenIssues() }
        contentController.onComplete = { [weak self] in
            guard let self else { return }
            self.onComplete?()
        }
        refreshFullDiskAccessStatus()
        fitWindowToContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func refreshFullDiskAccessStatus() {
        let status = statusProvider()
        contentController.apply(status: status)
        fitWindowToContent()
    }

    private func fitWindowToContent() {
        guard let window else { return }
        contentController.view.layoutSubtreeIfNeeded()
        let fitting = contentController.view.fittingSize
        if fitting.width > 0, fitting.height > 0 {
            window.setContentSize(NSSize(width: 540, height: fitting.height))
        }
    }
}

@MainActor
private final class OnboardingViewController: NSViewController {
    var onOpenSystemSettings: (() -> Void)?
    var onRecheckStatus: (() -> Void)?
    var onOpenIssues: (() -> Void)?
    var onComplete: (() -> Void)?

    private let fdaIconView = NSImageView()
    private let fdaStatusBadge = OnboardingPillView(
        fillColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.25),
        borderColor: NSColor.separatorColor
    )
    private let fdaStatusLabel = NSTextField(labelWithString: String(localized: "Not Enabled", comment: "Full Disk Access status when not granted."))
    private let continueButton = NSButton(frame: .zero)

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 540, height: 480))
        root.translatesAutoresizingMaskIntoConstraints = false

        let mainStack = NSStackView()
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 16
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(mainStack)

        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 540),
            mainStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            mainStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            mainStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 22),
            mainStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
        ])

        mainStack.addArrangedSubview(makeHeaderRow())
        mainStack.addArrangedSubview(makeBetaStatusCard())
        mainStack.addArrangedSubview(makeFullDiskAccessCard())
        mainStack.addArrangedSubview(makeQuickTipsLabel())
        mainStack.addArrangedSubview(makeFooterRow())

        for subview in mainStack.arrangedSubviews {
            subview.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        }

        view = root
    }

    override func cancelOperation(_ sender: Any?) {
        onComplete?()
    }

    func apply(status: FullDiskAccessStatus) {
        switch status {
        case .granted:
            let img = NSImage(systemSymbolName: "checkmark.shield.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
            fdaIconView.image = img
            fdaIconView.contentTintColor = .systemGreen
            fdaStatusLabel.stringValue = String(localized: "Granted", comment: "Full Disk Access status when granted.")
            fdaStatusLabel.textColor = .systemGreen
            fdaStatusBadge.setColors(
                fill: NSColor.systemGreen.withAlphaComponent(0.14),
                border: NSColor.systemGreen.withAlphaComponent(0.45)
            )
            continueButton.title = String(localized: "Get Started", comment: "Primary onboarding dismiss button when Full Disk Access is granted.")
        case .notGranted:
            let img = NSImage(systemSymbolName: "lock.shield", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
            fdaIconView.image = img
            fdaIconView.contentTintColor = .controlAccentColor
            fdaStatusLabel.stringValue = String(localized: "Not Enabled", comment: "Full Disk Access status when not granted.")
            fdaStatusLabel.textColor = .secondaryLabelColor
            fdaStatusBadge.setColors(
                fill: NSColor.quaternaryLabelColor.withAlphaComponent(0.22),
                border: NSColor.separatorColor
            )
            continueButton.title = String(localized: "Continue", comment: "Primary onboarding dismiss button when Full Disk Access is not yet enabled.")
        }
    }

    private func makeHeaderRow() -> NSView {
        let iconView = NSImageView()
        iconView.image = NSApplication.shared.applicationIconImage ?? NSImage(named: NSImage.applicationIconName)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 56),
            iconView.heightAnchor.constraint(equalToConstant: 56),
        ])

        let titleField = NSTextField(labelWithString: String(localized: "Welcome to WS Commander", comment: "Onboarding header title."))
        titleField.font = .systemFont(ofSize: 19, weight: .bold)
        titleField.textColor = .labelColor

        let badge = OnboardingPillView(
            fillColor: NSColor.controlAccentColor.withAlphaComponent(0.12),
            borderColor: NSColor.controlAccentColor.withAlphaComponent(0.35)
        )
        let subtitleField = NSTextField(labelWithString: String(localized: "Public Beta", comment: "Onboarding header beta pill label."))
        subtitleField.font = .systemFont(ofSize: 11, weight: .semibold)
        subtitleField.textColor = .controlAccentColor
        badge.addLabel(subtitleField, horizontalPadding: 8, verticalPadding: 2)

        let titleColumn = NSStackView(views: [titleField, badge])
        titleColumn.orientation = .vertical
        titleColumn.alignment = .leading
        titleColumn.spacing = 6

        let row = NSStackView(views: [iconView, titleColumn])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 14
        return row
    }

    private func makeBetaStatusCard() -> NSView {
        let card = OnboardingCardView(
            fillColor: NSColor.controlAccentColor.withAlphaComponent(0.08),
            borderColor: NSColor.controlAccentColor.withAlphaComponent(0.28)
        )

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "info.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        icon.contentTintColor = .controlAccentColor
        icon.setContentHuggingPriority(.required, for: .horizontal)

        let heading = NSTextField(labelWithString: String(localized: "Open-Source Public Beta", comment: "Beta info card heading in onboarding."))
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.textColor = .labelColor

        let headerRow = NSStackView(views: [icon, heading])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 8

        let body = NSTextField(wrappingLabelWithString: String(localized: "WS Commander is free, MIT open source (full code on GitHub), and backed by 500+ hours of testing and 1,300+ automated tests. As with any beta file manager, keep backups of irreplaceable data before large bulk or remote operations.", comment: "Beta info card explanation in onboarding."))
        body.font = .systemFont(ofSize: 12)
        body.textColor = .secondaryLabelColor
        body.maximumNumberOfLines = 0

        let stack = NSStackView(views: [headerRow, body])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        card.setContentStack(stack)
        return card
    }

    private func makeFullDiskAccessCard() -> NSView {
        let card = OnboardingCardView(
            fillColor: .controlBackgroundColor,
            borderColor: .separatorColor
        )

        fdaIconView.setContentHuggingPriority(.required, for: .horizontal)

        let heading = NSTextField(labelWithString: String(localized: "Full Disk Access (Recommended, Optional)", comment: "Full Disk Access card heading in onboarding."))
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.textColor = .labelColor

        fdaStatusLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        fdaStatusBadge.addLabel(fdaStatusLabel, horizontalPadding: 8, verticalPadding: 2)
        fdaStatusBadge.setContentHuggingPriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let headerRow = NSStackView(views: [fdaIconView, heading, spacer, fdaStatusBadge])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 8

        let body = NSTextField(wrappingLabelWithString: String(localized: "Basic folders already work with standard macOS prompts. Enabling Full Disk Access avoids repeated folder prompts and lets Find Files, Space sizing, Branch View, and Sync read protected ~/Library and backup folders. Note: if you later enable the optional local Automation API or MCP server, connected AI clients inherit WS Commander's file access.", comment: "Full Disk Access card explanation in onboarding."))
        body.font = .systemFont(ofSize: 12)
        body.textColor = .secondaryLabelColor
        body.maximumNumberOfLines = 0

        let openSettingsButton = NSButton(
            title: String(localized: "Open Privacy & Security Settings…", comment: "Button to open macOS Full Disk Access settings."),
            target: self,
            action: #selector(openSystemSettingsPressed(_:))
        )
        openSettingsButton.bezelStyle = .rounded
        openSettingsButton.setAccessibilityIdentifier("onboarding-open-fda-settings")

        let recheckButton = NSButton(
            title: String(localized: "Re-check Status", comment: "Button to re-check Full Disk Access status."),
            target: self,
            action: #selector(recheckStatusPressed(_:))
        )
        recheckButton.bezelStyle = .rounded
        recheckButton.setAccessibilityIdentifier("onboarding-recheck-fda")

        let buttonsRow = NSStackView(views: [openSettingsButton, recheckButton])
        buttonsRow.orientation = .horizontal
        buttonsRow.alignment = .centerY
        buttonsRow.spacing = 8

        let caption = NSTextField(wrappingLabelWithString: String(localized: "macOS may offer to quit and reopen WS Commander after you enable Full Disk Access.", comment: "Helper caption under Full Disk Access settings button."))
        caption.font = .systemFont(ofSize: 11)
        caption.textColor = .tertiaryLabelColor
        caption.maximumNumberOfLines = 0

        let stack = NSStackView(views: [headerRow, body, buttonsRow, caption])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        card.setContentStack(stack)
        headerRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return card
    }

    private func makeQuickTipsLabel() -> NSTextField {
        let tips = NSTextField(wrappingLabelWithString: String(localized: "Tip: Hardware F1–F12 keys switch automatically while focused (Settings > Keyboard). The local CLI and 30-tool MCP server are off by default (Settings > Automation).", comment: "Quick setup tips in onboarding."))
        tips.font = .systemFont(ofSize: 11.5)
        tips.textColor = .secondaryLabelColor
        tips.maximumNumberOfLines = 0
        return tips
    }

    private func makeFooterRow() -> NSView {
        let issuesButton = NSButton(
            title: String(localized: "Report Issue on GitHub…", comment: "Footer button opening GitHub Issues."),
            target: self,
            action: #selector(reportIssuePressed(_:))
        )
        issuesButton.bezelStyle = .rounded
        issuesButton.setAccessibilityIdentifier("onboarding-report-issue")

        continueButton.title = String(localized: "Continue", comment: "Primary onboarding dismiss button when Full Disk Access is not yet enabled.")
        continueButton.target = self
        continueButton.action = #selector(continuePressed(_:))
        continueButton.bezelStyle = .rounded
        continueButton.keyEquivalent = "\r"
        continueButton.setAccessibilityIdentifier("onboarding-continue")

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [issuesButton, spacer, continueButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        return row
    }

    @objc private func openSystemSettingsPressed(_ sender: Any?) { onOpenSystemSettings?() }
    @objc private func recheckStatusPressed(_ sender: Any?) { onRecheckStatus?() }
    @objc private func reportIssuePressed(_ sender: Any?) { onOpenIssues?() }
    @objc private func continuePressed(_ sender: Any?) { onComplete?() }
}

@MainActor
private final class OnboardingCardView: NSView {
    private let fillColor: NSColor
    private let borderColor: NSColor

    init(fillColor: NSColor, borderColor: NSColor) {
        self.fillColor = fillColor
        self.borderColor = borderColor
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false
        applyLayerColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func setContentStack(_ stack: NSStackView) {
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLayerColors()
    }

    private func applyLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fillColor.cgColor
            layer?.borderColor = borderColor.cgColor
        }
    }
}

@MainActor
private final class OnboardingPillView: NSView {
    private var fillColor: NSColor
    private var borderColor: NSColor

    init(fillColor: NSColor, borderColor: NSColor) {
        self.fillColor = fillColor
        self.borderColor = borderColor
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false
        applyLayerColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func addLabel(_ label: NSTextField, horizontalPadding: CGFloat, verticalPadding: CGFloat) {
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalPadding),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontalPadding),
            label.topAnchor.constraint(equalTo: topAnchor, constant: verticalPadding),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -verticalPadding),
        ])
    }

    func setColors(fill: NSColor, border: NSColor) {
        fillColor = fill
        borderColor = border
        applyLayerColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLayerColors()
    }

    private func applyLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fillColor.cgColor
            layer?.borderColor = borderColor.cgColor
        }
    }
}
