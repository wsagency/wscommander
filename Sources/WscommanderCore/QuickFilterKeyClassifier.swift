import Foundation

public enum QuickFilterKeyAction: Equatable, Sendable {
    case append(String)
    case deleteLast
    case clear
    case passThrough
}

public enum QuickFilterKeyClassifier {
    // NSEvent.ModifierFlags command, option, and control bit positions.
    private static let commandMask: UInt = 1 << 20
    private static let controlMask: UInt = 1 << 18

    public static func classify(characters: String, charactersIgnoringModifiers: String,
                                 keyCode: UInt16, modifierFlagsRawValue: UInt,
                                 filterText: String) -> QuickFilterKeyAction {
        guard modifierFlagsRawValue & (commandMask | controlMask) == 0 else { return .passThrough }
        if keyCode == 51 {
            return filterText.isEmpty ? .passThrough : .deleteLast
        }
        if keyCode == 53 {
            return filterText.isEmpty ? .passThrough : .clear
        }
        guard !characters.isEmpty,
              !containsFunctionKeyScalar(characters),
              !containsFunctionKeyScalar(charactersIgnoringModifiers),
              characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            return .passThrough
        }
        if characters == " " && filterText.isEmpty { return .passThrough }
        return .append(characters)
    }

    private static func containsFunctionKeyScalar(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0xF700...0xF8FF).contains(Int($0.value)) }
    }
}
