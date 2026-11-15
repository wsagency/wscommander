import Foundation

public enum KeyBindingPreset: String, Codable, CaseIterable, Sendable {
    case totalCommander
    case macOSStandard
}

public struct KeyModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let command = Self(rawValue: 1 << 0)
    public static let option = Self(rawValue: 1 << 1)
    public static let control = Self(rawValue: 1 << 2)
    public static let shift = Self(rawValue: 1 << 3)
    public static let function = Self(rawValue: 1 << 4)

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(UInt8.self)
        guard value & ~Self.all.rawValue == 0 else {
            throw DecodingError.dataCorruptedError(in: try decoder.singleValueContainer(), debugDescription: "Unknown key modifier bits.")
        }
        self.init(rawValue: value)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    private static let all: Self = [.command, .option, .control, .shift, .function]
}

public enum KeyDirection: String, Codable, Sendable {
    case left, right, up, down
}

public enum KeyCode: Codable, Hashable, Sendable {
    case character(String)
    case function(Int)
    case keypadDigit(Int)
    case keypadPlus
    case keypadMinus
    case keypadMultiply
    case insert
    case help
    case returnKey
    case keypadEnter
    case deleteBackward
    case forwardDelete
    case space
    case tab
    case escape
    case arrow(KeyDirection)
    case pageUp
    case pageDown
}

public enum BindingScope: String, Codable, CaseIterable, Sendable {
    case application
    case pane
    case paneBrief
    case commandLine
    case lister
    case search
    case directoryChooser
    case textEditing
    case palette
}

public struct KeyBinding: Codable, Hashable, Sendable {
    public let key: KeyCode
    public let modifiers: KeyModifiers
    public let scope: BindingScope

    public init(key: KeyCode, modifiers: KeyModifiers = [], scope: BindingScope = .application) {
        self.key = key
        self.modifiers = modifiers
        self.scope = scope
    }

    fileprivate var conflictIdentity: ConflictIdentity {
        let normalizedKey: KeyCode
        if case .character(let value) = key {
            normalizedKey = .character(value.lowercased())
        } else {
            normalizedKey = key
        }
        return ConflictIdentity(key: normalizedKey, modifiers: modifiers, scope: scope)
    }

    fileprivate struct ConflictIdentity: Hashable {
        let key: KeyCode
        let modifiers: KeyModifiers
        let scope: BindingScope
    }
}

public struct ReservedKeyBinding: Equatable, Sendable {
    public let binding: KeyBinding
    public let reason: String

    public init(binding: KeyBinding, reason: String) {
        self.binding = binding
        self.reason = reason
    }
}

public struct KeyBindingConflict: Equatable, Sendable {
    public let firstCommand: CommandID
    public let secondCommand: CommandID?
    public let binding: KeyBinding
    public let reservedReason: String?

    public init(firstCommand: CommandID, secondCommand: CommandID?, binding: KeyBinding, reservedReason: String?) {
        self.firstCommand = firstCommand
        self.secondCommand = secondCommand
        self.binding = binding
        self.reservedReason = reservedReason
    }
}

public enum KeyBindingAnalyzer {
    public static let macOSReservedBindings: [ReservedKeyBinding] = [
        ReservedKeyBinding(binding: KeyBinding(key: .space, modifiers: [.command]), reason: String(localized: "Spotlight search", bundle: .main, comment: "macOS system shortcut that a key binding conflicts with.")),
        ReservedKeyBinding(binding: KeyBinding(key: .tab, modifiers: [.command]), reason: String(localized: "Application switching", bundle: .main, comment: "macOS system shortcut that a key binding conflicts with.")),
        ReservedKeyBinding(binding: KeyBinding(key: .escape, modifiers: [.command, .option]), reason: String(localized: "Force Quit", bundle: .main, comment: "macOS system shortcut that a key binding conflicts with.")),
        ReservedKeyBinding(binding: KeyBinding(key: .character("3"), modifiers: [.command, .shift]), reason: String(localized: "Screenshot to file", bundle: .main, comment: "macOS system shortcut that a key binding conflicts with.")),
        ReservedKeyBinding(binding: KeyBinding(key: .character("4"), modifiers: [.command, .shift]), reason: String(localized: "Screenshot selection", bundle: .main, comment: "macOS system shortcut that a key binding conflicts with.")),
        ReservedKeyBinding(binding: KeyBinding(key: .character("5"), modifiers: [.command, .shift]), reason: String(localized: "Screenshot controls", bundle: .main, comment: "macOS system shortcut that a key binding conflicts with.")),
        ReservedKeyBinding(binding: KeyBinding(key: .function(2), modifiers: [.control]), reason: String(localized: "Keyboard focus on menu bar", bundle: .main, comment: "macOS system shortcut that a key binding conflicts with.")),
        ReservedKeyBinding(binding: KeyBinding(key: .function(3), modifiers: [.control]), reason: String(localized: "Keyboard focus on Dock", bundle: .main, comment: "macOS system shortcut that a key binding conflicts with."))
    ]

    public static func conflicts(
        in bindingsByCommand: [CommandID: [KeyBinding]],
        reserved: [ReservedKeyBinding] = macOSReservedBindings
    ) -> [KeyBindingConflict] {
        var owners: [KeyBinding.ConflictIdentity: (CommandID, KeyBinding)] = [:]
        var result: [KeyBindingConflict] = []
        let ordered = bindingsByCommand.keys.sorted { $0.rawValue < $1.rawValue }

        for command in ordered {
            for binding in bindingsByCommand[command] ?? [] {
                let identity = binding.conflictIdentity
                if let first = owners[identity], first.0 != command {
                    result.append(KeyBindingConflict(firstCommand: first.0, secondCommand: command,
                                                     binding: binding, reservedReason: nil))
                } else {
                    owners[identity] = (command, binding)
                }
                if let reservation = reserved.first(where: { $0.binding.conflictIdentity == identity }) {
                    result.append(KeyBindingConflict(firstCommand: command, secondCommand: nil,
                                                     binding: binding, reservedReason: reservation.reason))
                }
            }
        }
        return result
    }
}
