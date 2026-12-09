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
            WorkspaceThemeColors(chrome: 0x20252D, list: 0x171B22, alternate: 0x1C222B, text: 0xE8EDF5, accent: 0x79B9F2,
                                 folderText: 0x8BC8FF, markedRow: 0x35699E, cursorBorder: 0x79B9F2, secondaryText: 0x9AA6B8)
        case .commanderClassic:
            WorkspaceThemeColors(chrome: 0xDCE5EF, list: 0xF7FAFD, alternate: 0xEAF0F7, text: 0x142E4F, accent: 0x245A99,
                                 folderText: 0x144588, markedRow: 0x245A99, cursorBorder: 0x245A99, secondaryText: 0x566E8B)
        case .nord:
            WorkspaceThemeColors(chrome: 0x292F3B, list: 0x2E3440, alternate: 0x343C4A, text: 0xECEFF4, accent: 0x88C0D0,
                                 folderText: 0x8FBCBB, markedRow: 0x4C566A, cursorBorder: 0x88C0D0, secondaryText: 0xAEB8C9)
        case .dracula:
            WorkspaceThemeColors(chrome: 0x21222C, list: 0x282A36, alternate: 0x303241, text: 0xF8F8F2, accent: 0xBD93F9,
                                 folderText: 0x8BE9FD, markedRow: 0x6272A4, cursorBorder: 0xBD93F9, secondaryText: 0xB8BED9)
        case .solarizedLight:
            WorkspaceThemeColors(chrome: 0xEEE8D5, list: 0xFDF6E3, alternate: 0xF4EDDA, text: 0x334B51, accent: 0x126E9C,
                                 folderText: 0x268BD2, markedRow: 0x268BD2, cursorBorder: 0x126E9C, secondaryText: 0x657B83)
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
        palette = WorkspacePalette(
            chrome: (overrides.chrome ?? base.chrome).map(WorkspacePalette.color),
            list: (overrides.list ?? base.list).map(WorkspacePalette.color),
            alternate: (overrides.alternate ?? base.alternate).map(WorkspacePalette.color),
            text: (overrides.text ?? base.text).map(WorkspacePalette.color),
            accent: (overrides.accent ?? base.accent).map(WorkspacePalette.color),
            folderText: (overrides.folderText ?? base.folderText).map(WorkspacePalette.color),
            markedRow: (overrides.markedRow ?? base.markedRow).map(WorkspacePalette.color),
            cursorBorder: (overrides.cursorBorder ?? base.cursorBorder).map(WorkspacePalette.color),
            secondaryText: (overrides.secondaryText ?? base.secondaryText).map(WorkspacePalette.color)
        )
    }
}

struct WorkspacePalette: Equatable {
    let chrome: NSColor?
    let list: NSColor?
    let alternate: NSColor?
    let text: NSColor?
    let accent: NSColor?
    let folderText: NSColor?
    let markedRow: NSColor?
    let cursorBorder: NSColor?
    let secondaryText: NSColor?

    init(chrome: NSColor?, list: NSColor?, alternate: NSColor?, text: NSColor?, accent: NSColor?,
         folderText: NSColor? = nil, markedRow: NSColor? = nil, cursorBorder: NSColor? = nil,
         secondaryText: NSColor? = nil) {
        self.chrome = chrome
        self.list = list
        self.alternate = alternate
        self.text = text
        self.accent = accent
        self.folderText = folderText
        self.markedRow = markedRow
        self.cursorBorder = cursorBorder
        self.secondaryText = secondaryText
    }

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

extension FontWeightOption {
    var title: String {
        switch self {
        case .light: String(localized: "Light", comment: "Font weight option.")
        case .regular: String(localized: "Regular", comment: "Font weight option.")
        case .medium: String(localized: "Medium", comment: "Font weight option.")
        case .semibold: String(localized: "Semibold", comment: "Font weight option.")
        case .bold: String(localized: "Bold", comment: "Font weight option.")
        }
    }

    var nsWeight: NSFont.Weight {
        switch self {
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        }
    }

    var appKitWeight: Int {
        switch self {
        case .light: 3
        case .regular: 5
        case .medium: 6
        case .semibold: 8
        case .bold: 9
        }
    }
}

@MainActor
private enum ThemeFontResolver {
    enum Style {
        case regular
        case monospaced
        case monospacedDigits
    }

    static func resolve(name: String, size: CGFloat, weight: FontWeightOption, italic: Bool, style: Style) -> NSFont {
        let clampedSize = min(max(size, 8), 32)
        if name == "system" {
            let base: NSFont = switch style {
            case .regular: .systemFont(ofSize: clampedSize, weight: weight.nsWeight)
            case .monospaced: .monospacedSystemFont(ofSize: clampedSize, weight: weight.nsWeight)
            case .monospacedDigits: .monospacedDigitSystemFont(ofSize: clampedSize, weight: weight.nsWeight)
            }
            return applyItalic(italic, to: base, size: clampedSize)
        }
        if weight == .regular, !italic, let exact = NSFont(name: name, size: clampedSize) {
            return exact
        }
        let manager = NSFontManager.shared
        let traits: NSFontTraitMask = italic ? .italicFontMask : []
        if let familyMatch = manager.font(withFamily: name, traits: traits, weight: weight.appKitWeight, size: clampedSize) {
            return familyMatch
        }
        if let direct = NSFont(name: name, size: clampedSize) {
            var adjusted = direct
            if weight != .regular {
                let weightDelta = weight.appKitWeight - 5
                if weightDelta > 0 {
                    for _ in 0..<weightDelta { adjusted = manager.convert(adjusted, toHaveTrait: .boldFontMask) }
                }
            }
            return applyItalic(italic, to: adjusted, size: clampedSize)
        }
        let fallback = NSFont.systemFont(ofSize: clampedSize, weight: weight.nsWeight)
        return applyItalic(italic, to: fallback, size: clampedSize)
    }

    private static func applyItalic(_ italic: Bool, to font: NSFont, size: CGFloat) -> NSFont {
        guard italic else { return font }
        let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic))
        return NSFont(descriptor: descriptor, size: size)
            ?? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
    }
}

struct PaneTypography {
    let regular: NSFont
    let monospaced: NSFont
    let monospacedDigits: NSFont

    @MainActor
    init(_ panels: PanelSettings) {
        let preset = panels.selectedCustomTheme
        let name = preset?.fontName ?? panels.fontName
        let size = CGFloat(min(max(preset?.fontSize ?? panels.fontSize, 8), 32))
        let weight = preset?.fontWeight ?? panels.fontWeight
        let italic = preset?.fontItalic ?? panels.fontItalic
        regular = ThemeFontResolver.resolve(name: name, size: size, weight: weight, italic: italic, style: .regular)
        monospaced = ThemeFontResolver.resolve(name: name, size: size, weight: weight, italic: italic, style: .monospaced)
        monospacedDigits = ThemeFontResolver.resolve(name: name, size: size, weight: weight, italic: italic, style: .monospacedDigits)
    }

    var lineHeight: CGFloat {
        [regular, monospaced, monospacedDigits].map { ceil($0.ascender - $0.descender + max(0, $0.leading)) }.max() ?? 0
    }
}

struct UITypography {
    let regular: NSFont
    let medium: NSFont
    let small: NSFont
    let mono: NSFont

    @MainActor
    init(_ panels: PanelSettings) {
        let name = panels.uiFontName
        let baseSize = CGFloat(min(max(panels.uiFontSize, 9), 24))
        let weight = panels.uiFontWeight
        let italic = panels.uiFontItalic
        regular = ThemeFontResolver.resolve(name: name, size: baseSize, weight: weight, italic: italic, style: .regular)
        let emphasizedWeight: FontWeightOption = (weight == .regular || weight == .light) ? .medium : .bold
        medium = ThemeFontResolver.resolve(name: name, size: baseSize, weight: emphasizedWeight, italic: italic, style: .regular)
        small = ThemeFontResolver.resolve(name: name, size: max(9, baseSize - 2), weight: weight, italic: italic, style: .regular)
        mono = ThemeFontResolver.resolve(name: name, size: max(9, baseSize - 1), weight: weight, italic: italic, style: .monospaced)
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
final class WorkspaceThemeEditor: NSObject, NSTextFieldDelegate {
    private struct ColorControl {
        let key: WritableKeyPath<WorkspaceThemeColors, UInt32?>
        let inheritedColor: NSColor
        let inherit: NSButton
        let well: NSColorWell
    }

    private let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 520),
                                 styleMask: .titled, backing: .buffered, defer: false)
    private let name = NSTextField()
    private let base = NSPopUpButton()
    private let font = FontPickerControl()
    private let size: FontSizeControl
    private let weight = NSPopUpButton()
    private let italic = NSButton(checkboxWithTitle: String(localized: "Italic", comment: "Font italic toggle."), target: nil, action: nil)
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let id: UUID
    private let savedFont: String
    private let savedSize: Double
    private let submit: (CustomWorkspaceTheme) -> String?
    private var colors: [ColorControl] = []

    var onPreviewChange: ((CustomWorkspaceTheme) -> Void)?
    var onCancelPreview: (() -> Void)?

    /// Closes the shared color panel if one was ever opened, never creating it.
    /// `close()` rather than `orderOut(_:)`, because only closing also deactivates the color well the panel was editing.
    static func dismissSharedColorPanel() {
        guard NSColorPanel.sharedColorPanelExists else { return }
        NSColorPanel.shared.close()
    }

    init(preset: CustomWorkspaceTheme, title: String, submit: @escaping (CustomWorkspaceTheme) -> String?) {
        id = preset.id
        savedFont = preset.fontName
        savedSize = preset.fontSize
        size = FontSizeControl(value: preset.fontSize, min: 8, max: 32)
        self.submit = submit
        super.init()
        name.stringValue = preset.name
        name.delegate = self
        font.stringValue = preset.fontName
        font.setControlAccessibility(identifier: "theme-editor-font", label: String(localized: "Font", comment: "Theme editor font label."))
        font.onChange = { [weak self] _ in self?.nonColorControlChanged() }

        size.setControlAccessibility(identifier: "theme-editor-size", label: String(localized: "Font size", comment: "Theme editor font size label."))
        size.onChange = { [weak self] _ in self?.nonColorControlChanged() }

        for theme in WorkspaceTheme.allCases {
            base.addItem(withTitle: theme.title)
            base.lastItem?.representedObject = theme
        }
        if let item = base.itemArray.first(where: { $0.representedObject as? WorkspaceTheme == preset.base }) {
            base.select(item)
        }
        base.target = self
        base.action = #selector(refreshAndPreview)

        for option in FontWeightOption.allCases {
            weight.addItem(withTitle: option.title)
            weight.lastItem?.representedObject = option
        }
        if let item = weight.itemArray.first(where: { $0.representedObject as? FontWeightOption == preset.fontWeight }) {
            weight.select(item)
        }
        weight.target = self
        weight.action = #selector(typographyChanged)
        weight.setAccessibilityIdentifier("theme-editor-weight")
        weight.setAccessibilityLabel(String(localized: "Font weight", comment: "Accessibility label for font weight selector."))

        italic.state = preset.fontItalic ? .on : .off
        italic.target = self
        italic.action = #selector(typographyChanged)
        italic.setAccessibilityIdentifier("theme-editor-italic")
        italic.setAccessibilityLabel(String(localized: "Italic font style", comment: "Accessibility label for font italic checkbox."))

        name.setAccessibilityIdentifier("theme-editor-name")
        base.setAccessibilityIdentifier("theme-editor-base")

        let heading = NSTextField(labelWithString: title)
        heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize)

        let weightAndItalic = NSStackView(views: [weight, italic])
        weightAndItalic.orientation = .horizontal
        weightAndItalic.alignment = .centerY
        weightAndItalic.spacing = 12

        let colorItems: [NSView] = [
            colorCell(String(localized: "Workspace chrome"), id: "chrome", key: \.chrome,
                      colors: preset.colors, inherited: .windowBackgroundColor),
            colorCell(String(localized: "Panel background"), id: "list", key: \.list,
                      colors: preset.colors, inherited: .controlBackgroundColor),
            colorCell(String(localized: "Alternate row background"), id: "alternate", key: \.alternate,
                      colors: preset.colors, inherited: NSColor.alternatingContentBackgroundColors.last ?? .controlBackgroundColor),
            colorCell(String(localized: "Panel text"), id: "text", key: \.text,
                      colors: preset.colors, inherited: .labelColor),
            colorCell(String(localized: "Accent color"), id: "accent", key: \.accent,
                      colors: preset.colors, inherited: .controlAccentColor),
            colorCell(String(localized: "Folder text", comment: "Theme color override for directory names."), id: "folderText", key: \.folderText,
                      colors: preset.colors, inherited: .labelColor),
            colorCell(String(localized: "Marked row", comment: "Theme color override for marked row highlight."), id: "markedRow", key: \.markedRow,
                      colors: preset.colors, inherited: .controlAccentColor),
            colorCell(String(localized: "Cursor border", comment: "Theme color override for active cursor outline."), id: "cursorBorder", key: \.cursorBorder,
                      colors: preset.colors, inherited: .controlAccentColor),
            colorCell(String(localized: "Secondary text", comment: "Theme color override for secondary metadata columns."), id: "secondaryText", key: \.secondaryText,
                      colors: preset.colors, inherited: .secondaryLabelColor)
        ]

        var gridRows: [[NSView]] = []
        for idx in stride(from: 0, to: colorItems.count, by: 2) {
            if idx + 1 < colorItems.count {
                gridRows.append([colorItems[idx], colorItems[idx + 1]])
            } else {
                gridRows.append([colorItems[idx], NSView()])
            }
        }
        let colorGrid = NSGridView(views: gridRows)
        colorGrid.columnSpacing = 18
        colorGrid.rowSpacing = 8

        let rows: [NSView] = [
            heading,
            row(String(localized: "Theme name"), [name]),
            row(String(localized: "Base theme"), [base]),
            row(String(localized: "Font"), [font]),
            row(String(localized: "Font size"), [size]),
            row(String(localized: "Style", comment: "Theme editor label for font weight and italic style."), [weightAndItalic]),
            colorGrid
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
            name.widthAnchor.constraint(equalToConstant: 340),
            font.widthAnchor.constraint(equalTo: name.widthAnchor),
            base.widthAnchor.constraint(equalTo: name.widthAnchor),
            weight.widthAnchor.constraint(equalToConstant: 150),
            buttons.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -36),
            errorLabel.widthAnchor.constraint(equalTo: buttons.widthAnchor)
        ])
        sheet.contentView = content
        sheet.title = title
        let focus: [NSView] = [name, base] + font.focusableControls + size.focusableControls + [weight, italic]
            + colors.flatMap { [$0.inherit, $0.well] as [NSView] } + [cancel, save]
        for (current, next) in zip(focus, focus.dropFirst() + [name]) { current.nextKeyView = next }
        sheet.initialFirstResponder = name
    }

    func present(on parent: NSWindow) {
        parent.beginSheet(sheet) { [self] response in
            Self.dismissSharedColorPanel()
            sheet.orderOut(nil)
            if response != .OK {
                onCancelPreview?()
            }
        }
        refreshColors()
    }

    private var selectedBase: WorkspaceTheme { base.selectedItem?.representedObject as? WorkspaceTheme ?? .original }
    private var selectedWeight: FontWeightOption { weight.selectedItem?.representedObject as? FontWeightOption ?? .regular }

    private func row(_ title: String, _ controls: [NSView]) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.widthAnchor.constraint(equalToConstant: 156).isActive = true
        controls.first?.setAccessibilityLabel(title)
        let row = NSStackView(views: [label] + controls)
        row.alignment = .centerY
        row.spacing = 10
        return row
    }

    private func colorCell(_ title: String, id: String, key: WritableKeyPath<WorkspaceThemeColors, UInt32?>,
                           colors: WorkspaceThemeColors, inherited: NSColor) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.widthAnchor.constraint(equalToConstant: 140).isActive = true
        label.lineBreakMode = .byTruncatingTail
        let well = NSColorWell(style: .minimal)
        well.widthAnchor.constraint(equalToConstant: 52).isActive = true
        if #available(macOS 14.0, *) { well.supportsAlpha = false }
        well.setAccessibilityIdentifier("theme-editor-color-\(id)")
        well.setAccessibilityLabel(title)
        well.target = self
        well.action = #selector(colorValueChanged(_:))
        let inherit = NSButton(checkboxWithTitle: String(localized: "Use Base Color"), target: self, action: #selector(refreshAndPreview))
        inherit.controlSize = .small
        inherit.setAccessibilityIdentifier("theme-editor-inherit-\(id)")
        inherit.setAccessibilityLabel(String(localized: "Use the base color for \(title)", comment: "Accessibility label for inheriting a workspace theme color."))
        let value = colors[keyPath: key]
        inherit.state = value == nil ? .on : .off
        if let value { well.color = WorkspacePalette.color(value) }
        self.colors.append(ColorControl(key: key, inheritedColor: inherited, inherit: inherit, well: well))
        let row = NSStackView(views: [label, well, inherit])
        row.alignment = .centerY
        row.spacing = 8
        return row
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

    @objc private func refreshAndPreview() {
        refreshColors()
        nonColorControlChanged()
    }

    @objc private func typographyChanged() {
        nonColorControlChanged()
    }

    func controlTextDidChange(_ notification: Notification) {
        Self.dismissSharedColorPanel()
    }

    /// Editing anything other than a color well ends color picking, so the floating color panel does not linger.
    private func nonColorControlChanged() {
        Self.dismissSharedColorPanel()
        emitLivePreview()
    }

    @objc private func colorValueChanged(_ sender: NSColorWell) {
        if let index = colors.firstIndex(where: { $0.well === sender }) {
            colors[index].inherit.state = .off
            sender.isEnabled = true
        }
        emitLivePreview()
    }

    private func buildOverrides() -> WorkspaceThemeColors? {
        var overrides = WorkspaceThemeColors()
        for control in colors where control.inherit.state == .off {
            guard let rgb = WorkspacePalette.rgb(control.well.color) else { return nil }
            overrides[keyPath: control.key] = rgb
        }
        return overrides
    }

    private func emitLivePreview() {
        guard let overrides = buildOverrides() else { return }
        let draftName = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let previewName = draftName.isEmpty ? "Preview" : draftName
        let resolvedSize = size.resolvedValue() ?? savedSize
        let fontChoice = font.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedFont = fontChoice.isEmpty ? "system" : fontChoice
        let draft = CustomWorkspaceTheme(
            id: id,
            name: previewName,
            base: selectedBase,
            colors: overrides,
            fontName: resolvedFont,
            fontSize: resolvedSize,
            fontWeight: selectedWeight,
            fontItalic: italic.state == .on
        )
        onPreviewChange?(draft)
    }

    @objc private func save(_ sender: NSButton) {
        guard sheet.makeFirstResponder(nil) else { return }
        let name = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            showError(String(localized: "Enter a name for the theme."), focus: self.name)
            return
        }
        guard let size = size.resolvedValue(), (8...32).contains(size) else {
            showError(String(localized: "Font size must be between 8 and 32 points."), focus: self.size.textControl)
            return
        }
        let choice = font.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let fontName = choice.isEmpty ? "system" : choice
        guard fontName == "system"
                || fontName == savedFont
                || NSFont(name: fontName, size: size) != nil
                || NSFontManager.shared.font(withFamily: fontName, traits: [], weight: 5, size: size) != nil else {
            showError(String(localized: "Enter an installed font's PostScript name or “system”."), focus: self.font.focusableControls.first ?? self.font)
            return
        }
        guard let overrides = buildOverrides() else {
            if let badWell = colors.first(where: { $0.inherit.state == .off && WorkspacePalette.rgb($0.well.color) == nil })?.well {
                showError(String(localized: "Choose a solid color."), focus: badWell)
            }
            return
        }
        let preset = CustomWorkspaceTheme(
            id: id,
            name: name,
            base: selectedBase,
            colors: overrides,
            fontName: fontName,
            fontSize: size,
            fontWeight: selectedWeight,
            fontItalic: italic.state == .on
        )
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
