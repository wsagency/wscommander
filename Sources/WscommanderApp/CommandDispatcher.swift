import AppKit
import WscommanderCore
import WscommanderEditor
import WscommanderLister

struct CommandMenuInvocation {
    let commandID: CommandID
    let payload: Any?
}
@MainActor
final class CommandDispatcher: NSObject, NSMenuItemValidation {
    typealias Handler = @MainActor (Any?) -> Void
    typealias AvailabilityProvider = @MainActor () -> CommandAvailabilityContext
    typealias AdditionalValidator = @MainActor () -> Bool

    private let registry: CommandRegistry
    private let settings: SettingsCoordinator
    private let availabilityProvider: AvailabilityProvider
    private var handlers: [CommandID: Handler] = [:]
    private var additionalValidators: [CommandID: AdditionalValidator] = [:]
    // The inactive AppKit smoke supplies the window that would normally be key.
    var menuKeyWindow: () -> NSWindow? = { NSApp.keyWindow }

    init(registry: CommandRegistry, settings: SettingsCoordinator,
         availabilityProvider: @escaping AvailabilityProvider) {
        self.registry = registry
        self.settings = settings
        self.availabilityProvider = availabilityProvider
        super.init()
    }

    var commandRegistry: CommandRegistry { registry }
    func localizedTitle(for id: CommandID) -> String? {
        guard let definition = registry.command(id: id) else { return nil }
        return String(localized: String.LocalizationValue(definition.titleKey), comment: "Built-in command title shown in command labels.")
    }

    func register(_ id: CommandID, handler: @escaping Handler,
                  validator: AdditionalValidator? = nil) {
        precondition(registry.contains(id), "Handlers must target a registered command ID: \(id.rawValue)")
        handlers[id] = handler
        additionalValidators[id] = validator
    }

    func register(_ id: String, handler: @escaping Handler,
                  validator: AdditionalValidator? = nil) {
        register(CommandID(id), handler: handler, validator: validator)
    }

    // A Git selection belongs to its own window. Never route pane operations to
    // the background file manager while the review window is key.
    private func reviewAvailability(_ id: CommandID) -> Bool? {
        guard !isInvokingForAutomation,
              let review = menuKeyWindow()?.windowController as? GitReviewWindowController else { return nil }
        if id == "file.inspect" || id == "file.edit" { return review.canOpen }
        if id == "view.gitReview" || id.rawValue.hasPrefix("application.") || id.rawValue.hasPrefix("window.") { return nil }
        return false
    }

    func invoke(_ id: CommandID, sender: Any? = nil) -> Bool {
        if let available = reviewAvailability(id) {
            guard available, let review = menuKeyWindow()?.windowController as? GitReviewWindowController else { return false }
            review.openWorkingFile(edit: id == "file.edit")
            return true
        }
        guard let definition = registry.command(id: id), let handler = handlers[id],
              definition.availability.evaluate(availabilityProvider()).isAvailable,
              additionalValidators[id]?() != false else { return false }
        // What the command changes in a pane is the user's, unless a client invoked it.
        if isInvokingForAutomation { ViewChangeTurn.automation { handler(sender) } } else { ViewChangeTurn.user { handler(sender) } }
        if definition.surfaces.contains(.palette) { settings.recordRecentCommand(id) }
        return true
    }
    func isAvailable(_ id: CommandID) -> Bool {
        if let available = reviewAvailability(id) { return available }
        guard let definition = registry.command(id: id), handlers[id] != nil,
              definition.availability.evaluate(availabilityProvider()).isAvailable,
              additionalValidators[id]?() != false else { return false }
        return true
    }

    func invoke(_ id: String, sender: Any? = nil) -> Bool { invoke(CommandID(id), sender: sender) }

    /// True while a command runs that an automation client invoked (`command.run`). A handler
    /// reads it in the turn it is called in, to tell the client's choice from the user's: the
    /// Lister shows a file a client chose without WebKit or Quick Look.
    private(set) var isInvokingForAutomation = false

    /// Invokes a command for an automation client.
    func invokeForAutomation(_ id: CommandID) -> Bool {
        let outer = isInvokingForAutomation
        isInvokingForAutomation = true
        defer { isInvokingForAutomation = outer }
        return invoke(id)
    }

    @objc func dispatchMenuItem(_ sender: NSMenuItem) { dispatchCommand(sender) }

    @objc func dispatchEditMenuItem(_ sender: NSMenuItem) {
        guard let editing = FocusedTextEditing(in: menuKeyWindow()) else {
            dispatchMenuItem(sender)
            return
        }
        if let id = sender.representedObject as? String, let action = TextEditAction(rawValue: id) {
            editing.perform(action, sender: sender)
        }
    }

    @objc func dispatchCommand(_ sender: Any?) {
        if let item = sender as? NSMenuItem {
            if let invocation = item.representedObject as? CommandMenuInvocation {
                _ = invoke(invocation.commandID, sender: invocation.payload)
            } else if let rawID = item.representedObject as? String {
                _ = invoke(rawID, sender: item)
            }
        } else if let item = sender as? NSToolbarItem {
            _ = invoke(item.itemIdentifier.rawValue, sender: item)
        } else if let button = sender as? NSButton, let rawID = button.identifier?.rawValue {
            _ = invoke(rawID, sender: button)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let id: CommandID
        if let invocation = menuItem.representedObject as? CommandMenuInvocation {
            id = invocation.commandID
        } else if let rawID = menuItem.representedObject as? String {
            id = CommandID(rawID)
        } else {
            return false
        }
        if menuItem.action == #selector(dispatchEditMenuItem(_:)), let editing = FocusedTextEditing(in: menuKeyWindow()) {
            guard let action = TextEditAction(rawValue: id.rawValue) else { return false }
            return editing.canPerform(action)
        }
        return isAvailable(id)
    }

    func effectiveBindings(for id: CommandID) -> [KeyBinding] {
        settings.settings.keyboard.bindings[id]
            ?? registry.command(id: id)?.bindings(for: settings.settings.keyboard.preset)
            ?? []
    }

    @discardableResult
    func route(_ event: NSEvent, scope: BindingScope, sender: Any? = nil) -> Bool {
        guard let binding = AppKitKeyBindingAdapter.binding(for: event, scope: scope) else { return false }
        let editing = FocusedTextEditing(in: event.window ?? menuKeyWindow())
        if editing?.performKeyBinding(binding) == true { return true }
        let sender = sender ?? event
        let allowsFileShortcuts = editing == nil
        if invoke(binding, sender: sender, allowsFileShortcuts: allowsFileShortcuts) { return true }
        guard case .function = binding.key else { return false }
        // Brief view has its own navigation keys; function keys also belong to the pane.
        if scope == .paneBrief,
           invoke(KeyBinding(key: binding.key, modifiers: binding.modifiers, scope: .pane),
                  sender: sender, allowsFileShortcuts: allowsFileShortcuts) {
            return true
        }
        // AppKit can include Fn on the hardware F-key event. An explicit Fn binding gets
        // the first chance, and the ordinary function-key binding still works.
        guard binding.modifiers.contains(.function) else { return false }
        let modifiers = binding.modifiers.subtracting(.function)
        return invoke(KeyBinding(key: binding.key, modifiers: modifiers, scope: scope),
                      sender: sender, allowsFileShortcuts: allowsFileShortcuts)
            || (scope == .paneBrief && invoke(KeyBinding(key: binding.key, modifiers: modifiers, scope: .pane),
                                            sender: sender, allowsFileShortcuts: allowsFileShortcuts))
    }

    private func invoke(_ binding: KeyBinding, sender: Any, allowsFileShortcuts: Bool) -> Bool {
        for definition in registry.commands where effectiveBindings(for: definition.id).contains(binding) {
            if !allowsFileShortcuts, TextEditAction.sharesEditMenuItem(with: definition.id) { continue }
            if invoke(definition.id, sender: sender) { return true }
        }
        return false
    }
}

extension CommandDispatcher: ListerCommandRouting {
    func routeListerKey(_ event: NSEvent) -> Bool { route(event, scope: .lister) }
}

enum TextEditAction: String, CaseIterable {
    case cut = "file.cutClipboard"
    case copy = "file.copyClipboard"
    case paste = "file.pasteClipboard"
    case selectAll = "pane.selectAll"

    var title: String {
        switch self {
        case .cut: String(localized: "Cut", comment: "Edit menu action for selected text.")
        case .copy: String(localized: "Copy", comment: "Edit menu action for selected text.")
        case .paste: String(localized: "Paste", comment: "Edit menu action for inserting text from the clipboard.")
        case .selectAll: String(localized: "Select All", comment: "Edit menu action for selecting text.")
        }
    }

    var key: KeyCode {
        switch self {
        case .cut: .character("x")
        case .copy: .character("c")
        case .paste: .character("v")
        case .selectAll: .character("a")
        }
    }

    var selector: Selector {
        switch self {
        case .cut: #selector(NSText.cut(_:))
        case .copy: #selector(NSText.copy(_:))
        case .paste: #selector(NSText.paste(_:))
        case .selectAll: #selector(NSText.selectAll(_:))
        }
    }

    static func sharesEditMenuItem(with id: CommandID) -> Bool {
        Self(rawValue: id.rawValue) != nil || id == "file.pasteMove"
    }
}

@MainActor
struct FocusedTextEditing {
    private let target: NSResponder?
    private let isEditable: Bool

    init?(in window: NSWindow?) {
        let responder = window?.firstResponder
        let editor = (responder as? NSText) ?? (responder as? NSTextField)?.currentEditor()
        if let preview = (window as? ListerWindow)?.previewClipboardTarget?() {
            target = preview
            isEditable = false
        } else if let editor, editor.isSelectable {
            target = editor
            isEditable = editor.isEditable
        } else {
            // The editor and Lister own these shortcuts even when focus is on a button.
            guard window is TextEditorWindow || window is ListerWindow else { return nil }
            target = nil
            isEditable = false
        }
    }

    func canPerform(_ action: TextEditAction) -> Bool {
        guard let target, target.responds(to: action.selector),
              isEditable || (action != .cut && action != .paste) else { return false }
        if let hex = target as? ListerHexTableView, action == .copy { return hex.canCopyRows }
        let item = NSMenuItem(title: "", action: action.selector, keyEquivalent: "")
        return (target as? NSUserInterfaceValidations)?.validateUserInterfaceItem(item) ?? true
    }

    func perform(_ action: TextEditAction, sender: Any? = nil) {
        guard canPerform(action) else { return }
        _ = target?.tryToPerform(action.selector, with: sender)
    }

    func performKeyEquivalent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              let binding = AppKitKeyBindingAdapter.binding(for: event, scope: .textEditing) else { return false }
        return performKeyBinding(binding)
    }

    func performKeyBinding(_ binding: KeyBinding) -> Bool {
        guard binding.modifiers == .command,
              let action = TextEditAction.allCases.first(where: { $0.key == binding.key }) else { return false }
        // A disabled action still belongs to the focused text. Never fall back to the pane.
        perform(action)
        return true
    }
}

@MainActor
enum AppKitKeyBindingAdapter {
    static func binding(for event: NSEvent, scope: BindingScope) -> KeyBinding? {
        guard let key = keyCode(for: event) else { return nil }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift, .function])
        var normalized: KeyModifiers = []
        if modifiers.contains(.command) { normalized.insert(.command) }
        if modifiers.contains(.option) { normalized.insert(.option) }
        if modifiers.contains(.control) { normalized.insert(.control) }
        if modifiers.contains(.shift) { normalized.insert(.shift) }
        // Arrow events carry `.function`; the arrow identity already includes that fact.
        let isArrow: Bool
        if case .arrow = key { isArrow = true } else { isArrow = false }
        if modifiers.contains(.function), !isArrow { normalized.insert(.function) }
        return KeyBinding(key: key, modifiers: normalized, scope: scope)
    }

    static func menuEquivalent(for binding: KeyBinding) -> (key: String, modifiers: NSEvent.ModifierFlags)? {
        let key: String
        switch binding.key {
        case .character(let value): key = value
        case .function(let number) where (1...20).contains(number): key = String(UnicodeScalar(0xF703 + number)!)
        case .space: key = " "
        case .tab: key = "\t"
        case .escape: key = "\u{1b}"
        case .returnKey: key = "\r"
        case .keypadEnter: key = "\u{3}"
        case .deleteBackward: key = "\u{7f}"
        case .forwardDelete: key = "\u{f728}"
        case .arrow(.up): key = "\u{f700}"
        case .arrow(.down): key = "\u{f701}"
        case .arrow(.left): key = "\u{f702}"
        case .arrow(.right): key = "\u{f703}"
        case .pageUp: key = "\u{f72c}"
        case .pageDown: key = "\u{f72d}"
        case .insert: key = "\u{f727}"
        case .help: key = "\u{f746}"
        case .keypadDigit, .keypadPlus, .keypadMinus, .keypadMultiply, .function:
            return nil
        }

        var modifiers: NSEvent.ModifierFlags = []
        if binding.modifiers.contains(.command) { modifiers.insert(.command) }
        if binding.modifiers.contains(.option) { modifiers.insert(.option) }
        if binding.modifiers.contains(.control) { modifiers.insert(.control) }
        if binding.modifiers.contains(.shift) { modifiers.insert(.shift) }
        if binding.modifiers.contains(.function) { modifiers.insert(.function) }
        return (key, modifiers)
    }

    private static func keyCode(for event: NSEvent) -> KeyCode? {
        switch event.keyCode {
        case 122: return .function(1)
        case 120: return .function(2)
        case 99: return .function(3)
        case 118: return .function(4)
        case 96: return .function(5)
        case 97: return .function(6)
        case 98: return .function(7)
        case 100: return .function(8)
        case 101: return .function(9)
        case 109: return .function(10)
        case 103: return .function(11)
        case 111: return .function(12)
        case 105: return .function(13)
        case 107: return .function(14)
        case 113: return .function(15)
        case 106: return .function(16)
        case 64: return .function(17)
        case 79: return .function(18)
        case 80: return .function(19)
        case 90: return .function(20)
        case 53: return .escape
        case 48: return .tab
        case 49: return .space
        case 36: return .returnKey
        case 76: return .keypadEnter
        case 114: return event.charactersIgnoringModifiers == "\u{f727}" ? .insert : .help
        case 51: return .deleteBackward
        case 117: return .forwardDelete
        case 123: return .arrow(.left)
        case 124: return .arrow(.right)
        case 125: return .arrow(.down)
        case 126: return .arrow(.up)
        case 116: return .pageUp
        case 121: return .pageDown
        case 69: return .keypadPlus
        case 78: return .keypadMinus
        case 67: return .keypadMultiply
        case 82: return .keypadDigit(0)
        case 83: return .keypadDigit(1)
        case 84: return .keypadDigit(2)
        case 85: return .keypadDigit(3)
        case 86: return .keypadDigit(4)
        case 87: return .keypadDigit(5)
        case 88: return .keypadDigit(6)
        case 89: return .keypadDigit(7)
        case 91: return .keypadDigit(8)
        case 92: return .keypadDigit(9)
        default:
            guard let characters = event.charactersIgnoringModifiers, !characters.isEmpty else { return nil }
            return .character(characters.lowercased())
        }
    }
}
