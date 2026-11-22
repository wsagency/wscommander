import AppKit
import WscommanderCore

extension WorkspaceTheme {
    var title: String {
        switch self {
        case .original: String(localized: "WS Commander (System)")
        case .originalLight: String(localized: "WS Commander Light")
        case .originalDark: String(localized: "WS Commander Dark")
        case .macSystem: String(localized: "macOS (System)")
        case .macLight: String(localized: "macOS Light")
        case .macDark: String(localized: "macOS Dark")
        case .glassSystem: String(localized: "Glass (System)")
        case .glassLight: String(localized: "Glass Light")
        case .glassDark: String(localized: "Glass Dark")
        case .commanderClassic: String(localized: "Commander Classic")
        case .nord: "Nord"
        case .dracula: "Dracula"
        case .solarizedLight: "Solarized Light"
        }
    }

    var appearanceName: NSAppearance.Name? {
        switch self {
        case .originalLight, .macLight, .glassLight, .commanderClassic, .solarizedLight: .aqua
        case .originalDark, .macDark, .glassDark, .nord, .dracula: .darkAqua
        case .original, .macSystem, .glassSystem: nil
        }
    }

    var usesNativeStyle: Bool {
        switch self {
        case .macSystem, .macLight, .macDark, .glassSystem, .glassLight, .glassDark: true
        default: false
        }
    }

    var usesGlass: Bool {
        self == .glassSystem || self == .glassLight || self == .glassDark
    }

    var colors: WorkspaceThemeColors {
        switch self {
        case .originalDark:
            WorkspaceThemeColors(chrome: 0x20252D, list: 0x171B22, alternate: 0x1C222B, text: 0xE8EDF5, accent: 0x79B9F2)
        case .commanderClassic:
            WorkspaceThemeColors(chrome: 0xDCE5EF, list: 0xF7FAFD, alternate: 0xEAF0F7, text: 0x142E4F, accent: 0x245A99)
        case .nord:
            WorkspaceThemeColors(chrome: 0x292F3B, list: 0x2E3440, alternate: 0x343C4A, text: 0xECEFF4, accent: 0x88C0D0)
        case .dracula:
            WorkspaceThemeColors(chrome: 0x21222C, list: 0x282A36, alternate: 0x303241, text: 0xF8F8F2, accent: 0xBD93F9)
        case .solarizedLight:
            WorkspaceThemeColors(chrome: 0xEEE8D5, list: 0xFDF6E3, alternate: 0xF4EDDA, text: 0x334B51, accent: 0x126E9C)
        default: WorkspaceThemeColors()
        }
    }
}

struct WorkspaceAppearance: Equatable {
    let theme: WorkspaceTheme
    let palette: WorkspacePalette

    init(theme: WorkspaceTheme = .original, overrides: WorkspaceThemeColors = .init()) {
        self.theme = theme
        let base = theme.colors
        palette = WorkspacePalette(chrome: (overrides.chrome ?? base.chrome).map(WorkspacePalette.color),
                                   list: (overrides.list ?? base.list).map(WorkspacePalette.color),
                                   alternate: (overrides.alternate ?? base.alternate).map(WorkspacePalette.color),
                                   text: (overrides.text ?? base.text).map(WorkspacePalette.color),
                                   accent: (overrides.accent ?? base.accent).map(WorkspacePalette.color))
    }
}

struct WorkspacePalette: Equatable {
    let chrome: NSColor?
    let list: NSColor?
    let alternate: NSColor?
    let text: NSColor?
    let accent: NSColor?

    var statusText: NSColor {
        guard let background = chrome?.usingColorSpace(.sRGB) else { return .secondaryLabelColor }
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(background.redComponent)
            + 0.7152 * linear(background.greenComponent) + 0.0722 * linear(background.blueComponent)
        return luminance >= 0.179 ? .black : .white
    }

    static func color(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    static func rgb(_ color: NSColor) -> UInt32? {
        guard let color = color.usingColorSpace(.sRGB) else { return nil }
        func channel(_ value: CGFloat) -> UInt32 {
            UInt32((min(max(0, value), 1) * 255).rounded())
        }
        return (channel(color.redComponent) << 16) | (channel(color.greenComponent) << 8) | channel(color.blueComponent)
    }
}

struct PaneTypography {
    let regular: NSFont
    let monospaced: NSFont
    let monospacedDigits: NSFont

    init(_ panels: PanelSettings) {
        let preset = panels.selectedCustomTheme
        let name = preset?.fontName ?? panels.fontName
        let size = CGFloat(min(max(preset?.fontSize ?? panels.fontSize, 8), 32))
        let installedFont = name == "system" ? nil : NSFont(name: name, size: size)
        regular = installedFont ?? .systemFont(ofSize: size)
        let customFont = preset == nil ? nil : installedFont
        monospaced = customFont ?? .monospacedSystemFont(ofSize: size, weight: .regular)
        monospacedDigits = customFont ?? .monospacedDigitSystemFont(ofSize: size, weight: .regular)
    }

    var lineHeight: CGFloat {
        [regular, monospaced, monospacedDigits].map { ceil($0.ascender - $0.descender + max(0, $0.leading)) }.max() ?? 0
    }
}

extension PanelSettings {
    var workspaceAppearance: WorkspaceAppearance {
        WorkspaceAppearance(theme: theme, overrides: selectedCustomTheme?.colors ?? .init())
    }

    @MainActor
    func workspaceThemeMenuItems(target: AnyObject? = nil, action: Selector? = nil) -> [NSMenuItem] {
        func item(title: String, selection: WorkspaceThemeSelection) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = selection
            item.state = selection == themeSelection ? .on : .off
            return item
        }
        var items: [NSMenuItem] = []
        for theme in WorkspaceTheme.allCases {
            if theme == .macSystem || theme == .glassSystem || theme == .commanderClassic {
                items.append(.separator())
            }
            items.append(item(title: theme.title, selection: .builtIn(theme)))
        }
        if !customThemes.isEmpty {
            items.append(.separator())
            items += customThemes.map { preset in
                item(title: String(localized: "\(preset.name) (Custom)", comment: "Custom workspace theme name in a theme picker."),
                     selection: .custom(preset.id))
            }
        }
        return items
    }
}

@MainActor
final class WorkspaceThemeEditor: NSObject {
    private struct ColorControl {
        let key: WritableKeyPath<WorkspaceThemeColors, UInt32?>
        let inheritedColor: NSColor
        let inherit: NSButton
        let well: NSColorWell
    }

    private let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 430),
                                 styleMask: .titled, backing: .buffered, defer: false)
    private let name = NSTextField()
    private let base = NSPopUpButton()
    private let font = NSComboBox()
    private let size = NSTextField()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let id: UUID
    private let savedFont: String
    private let savedSize: Double
    private let displayedSize: String
    private let systemFontTitle = String(localized: "System Font")
    private let submit: (CustomWorkspaceTheme) -> String?
    private var colors: [ColorControl] = []

    init(preset: CustomWorkspaceTheme, title: String, submit: @escaping (CustomWorkspaceTheme) -> String?) {
        id = preset.id
        savedFont = preset.fontName
        savedSize = preset.fontSize
        displayedSize = preset.fontSize.formatted(.number.precision(.fractionLength(0...6)))
        self.submit = submit
        super.init()
        name.stringValue = preset.name
        font.addItem(withObjectValue: systemFontTitle)
        font.addItems(withObjectValues: NSFontManager.shared.availableFonts.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        })
        font.completes = true
        font.stringValue = preset.fontName == "system" ? systemFontTitle : preset.fontName
        size.stringValue = displayedSize
        for theme in WorkspaceTheme.allCases {
            base.addItem(withTitle: theme.title)
            base.lastItem?.representedObject = theme
        }
        if let item = base.itemArray.first(where: { $0.representedObject as? WorkspaceTheme == preset.base }) {
            base.select(item)
        }
        base.target = self
        base.action = #selector(refreshColors)
        name.setAccessibilityIdentifier("theme-editor-name")
        base.setAccessibilityIdentifier("theme-editor-base")
        font.setAccessibilityIdentifier("theme-editor-font")
        size.setAccessibilityIdentifier("theme-editor-size")

        let heading = NSTextField(labelWithString: title)
        heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let rows = [
            heading,
            row(String(localized: "Theme name"), [name]),
            row(String(localized: "Base theme"), [base]),
            row(String(localized: "Font"), [font]),
            row(String(localized: "Font size"), [size]),
            colorRow(String(localized: "Workspace chrome"), id: "chrome", key: \.chrome,
                     colors: preset.colors, inherited: .windowBackgroundColor),
            colorRow(String(localized: "Panel background"), id: "list", key: \.list,
                     colors: preset.colors, inherited: .controlBackgroundColor),
            colorRow(String(localized: "Alternate row background"), id: "alternate", key: \.alternate,
                     colors: preset.colors, inherited: NSColor.alternatingContentBackgroundColors.last ?? .controlBackgroundColor),
            colorRow(String(localized: "Panel text"), id: "text", key: \.text,
                     colors: preset.colors, inherited: .labelColor),
            colorRow(String(localized: "Accent color"), id: "accent", key: \.accent,
                     colors: preset.colors, inherited: .controlAccentColor)
        ]
        let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        cancel.setAccessibilityIdentifier("theme-editor-cancel")
        let save = NSButton(title: String(localized: "Save"), target: self, action: #selector(save(_:)))
        save.keyEquivalent = "\r"
        save.setAccessibilityIdentifier("theme-editor-save")
        let buttons = NSStackView(views: [NSView(), cancel, save])
        buttons.spacing = 8
        errorLabel.textColor = .systemRed
        errorLabel.maximumNumberOfLines = 2
        errorLabel.setAccessibilityIdentifier("theme-editor-error")
        errorLabel.isHidden = true

        let form = NSStackView(views: rows + [errorLabel, buttons])
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 10
        form.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        form.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(form)
        NSLayoutConstraint.activate([
            form.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            form.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            form.topAnchor.constraint(equalTo: content.topAnchor),
            form.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            name.widthAnchor.constraint(equalToConstant: 312),
            font.widthAnchor.constraint(equalTo: name.widthAnchor),
            base.widthAnchor.constraint(equalTo: name.widthAnchor),
            size.widthAnchor.constraint(equalToConstant: 80),
            buttons.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -36),
            errorLabel.widthAnchor.constraint(equalTo: buttons.widthAnchor)
        ])
        sheet.contentView = content
        sheet.title = title
        let focus: [NSView] = [name, base, font, size] + colors.flatMap { [$0.inherit, $0.well] as [NSView] } + [cancel, save]
        for (current, next) in zip(focus, focus.dropFirst() + [name]) { current.nextKeyView = next }
        sheet.initialFirstResponder = name
    }

    func present(on parent: NSWindow) {
        parent.beginSheet(sheet) { [self] _ in sheet.orderOut(nil) }
        refreshColors()
    }

    private var selectedBase: WorkspaceTheme { base.selectedItem?.representedObject as? WorkspaceTheme ?? .original }

    private func row(_ title: String, _ controls: [NSControl]) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.widthAnchor.constraint(equalToConstant: 166).isActive = true
        controls.first?.setAccessibilityLabel(title)
        let row = NSStackView(views: [label] + controls)
        row.alignment = .centerY
        row.spacing = 10
        return row
    }

    private func colorRow(_ title: String, id: String, key: WritableKeyPath<WorkspaceThemeColors, UInt32?>,
                          colors: WorkspaceThemeColors, inherited: NSColor) -> NSStackView {
        let well = NSColorWell(style: .minimal)
        well.widthAnchor.constraint(equalToConstant: 64).isActive = true
        if #available(macOS 14.0, *) { well.supportsAlpha = false }
        well.setAccessibilityIdentifier("theme-editor-color-\(id)")
        let inherit = NSButton(checkboxWithTitle: String(localized: "Use Base Color"), target: self, action: #selector(refreshColors))
        inherit.setAccessibilityIdentifier("theme-editor-inherit-\(id)")
        inherit.setAccessibilityLabel(String(localized: "Use the base color for \(title)", comment: "Accessibility label for inheriting a workspace theme color."))
        let value = colors[keyPath: key]
        inherit.state = value == nil ? .on : .off
        if let value { well.color = WorkspacePalette.color(value) }
        self.colors.append(ColorControl(key: key, inheritedColor: inherited, inherit: inherit, well: well))
        return row(title, [well, inherit])
    }

    @objc private func refreshColors() {
        let theme = selectedBase
        let appearance = theme.appearanceName.flatMap { NSAppearance(named: $0) } ?? sheet.effectiveAppearance
        appearance.performAsCurrentDrawingAppearance {
            for control in colors {
                let inherited = control.inherit.state == .on
                control.well.isEnabled = !inherited
                if inherited {
                    let color = theme.colors[keyPath: control.key].map(WorkspacePalette.color) ?? control.inheritedColor
                    control.well.color = color.usingColorSpace(.sRGB) ?? color
                }
            }
        }
    }

    @objc private func save(_ sender: NSButton) {
        guard sheet.makeFirstResponder(nil) else { return }
        let name = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            showError(String(localized: "Enter a name for the theme."), focus: self.name)
            return
        }
        let inputSize = size.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let size = inputSize == displayedSize ? savedSize : try? Double(inputSize, format: .number, lenient: false)
        guard let size, (8...32).contains(size) else {
            showError(String(localized: "Font size must be between 8 and 32 points."), focus: self.size)
            return
        }
        let choice = font.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let font = choice.isEmpty || choice == systemFontTitle ? "system" : choice
        guard font == "system" || font == savedFont || NSFont(name: font, size: size) != nil else {
            showError(String(localized: "Enter an installed font's PostScript name or “system”."), focus: self.font)
            return
        }
        var overrides = WorkspaceThemeColors()
        for control in colors where control.inherit.state == .off {
            guard let rgb = WorkspacePalette.rgb(control.well.color) else {
                showError(String(localized: "Choose a solid color."), focus: control.well)
                return
            }
            overrides[keyPath: control.key] = rgb
        }
        let preset = CustomWorkspaceTheme(id: id, name: name, base: selectedBase, colors: overrides,
                                          fontName: font, fontSize: size)
        if let error = submit(preset) { showError(error, focus: self.name) }
        else { sheet.sheetParent?.endSheet(sheet, returnCode: .OK) }
    }

    @objc private func cancel(_ sender: NSButton) { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) }

    private func showError(_ message: String, focus: NSView) {
        errorLabel.stringValue = message
        errorLabel.isHidden = false
        sheet.makeFirstResponder(focus)
        NSAccessibility.post(element: sheet, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}
