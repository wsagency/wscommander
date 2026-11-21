import AppKit
import WscommanderCore

extension WorkspaceTheme {
    var title: String {
        switch self {
        case .original: String(localized: "WS Commander")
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
        case .macLight, .glassLight, .commanderClassic, .solarizedLight: .aqua
        case .macDark, .glassDark, .nord, .dracula: .darkAqua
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

    var palette: WorkspacePalette? {
        switch self {
        case .commanderClassic:
            WorkspacePalette(chrome: 0xDCE5EF, list: 0xF7FAFD, alternate: 0xEAF0F7, text: 0x142E4F, accent: 0x245A99)
        case .nord:
            WorkspacePalette(chrome: 0x292F3B, list: 0x2E3440, alternate: 0x343C4A, text: 0xECEFF4, accent: 0x88C0D0)
        case .dracula:
            WorkspacePalette(chrome: 0x21222C, list: 0x282A36, alternate: 0x303241, text: 0xF8F8F2, accent: 0xBD93F9)
        case .solarizedLight:
            WorkspacePalette(chrome: 0xEEE8D5, list: 0xFDF6E3, alternate: 0xF4EDDA, text: 0x334B51, accent: 0x126E9C)
        default: nil
        }
    }
}

struct WorkspacePalette {
    let chrome: NSColor
    let list: NSColor
    let alternate: NSColor
    let text: NSColor
    let accent: NSColor

    init(chrome: UInt32, list: UInt32, alternate: UInt32, text: UInt32, accent: UInt32) {
        self.chrome = Self.color(chrome)
        self.list = Self.color(list)
        self.alternate = Self.color(alternate)
        self.text = Self.color(text)
        self.accent = Self.color(accent)
    }

    private static func color(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}
