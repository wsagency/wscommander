import AppKit
import WscommanderCore

@MainActor
final class CommandMenuBuilder {

    private let registry: CommandRegistry
    private let dispatcher: CommandDispatcher
    private let stateProvider: @MainActor (CommandID) -> NSControl.StateValue?
    private(set) var menuItems: [CommandID: [NSMenuItem]] = [:]

    init(registry: CommandRegistry, dispatcher: CommandDispatcher,
         stateProvider: @escaping @MainActor (CommandID) -> NSControl.StateValue? = { _ in nil }) {
        self.registry = registry
        self.dispatcher = dispatcher
        self.stateProvider = stateProvider
    }

    func buildMainMenu() -> NSMenu {
        menuItems.removeAll(keepingCapacity: true)
        let mainMenu = NSMenu()
        for title in BuiltInCommands.menuOrder {
            let rootItem = NSMenuItem()
            let submenu = NSMenu(title: Self.localizedMenuTitle(title))
            rootItem.submenu = submenu
            mainMenu.addItem(rootItem)
            addCommands(in: submenu, menuPath: [title])
        }
        refreshBindings()
        return mainMenu
    }
    func menuItem(for id: CommandID) -> NSMenuItem? { menuItems[id]?.first }

    func refreshBindings() {
        for definition in registry.commands {
            guard let items = menuItems[definition.id] else { continue }
            for item in items { applyBindings(for: definition, to: item) }
        }
    }

    func functionKeyLabel(for id: CommandID, fallback: String) -> String {
        let titleKey: String
        switch id.rawValue {
        case "file.inspect": titleKey = "F3 View"
        case "file.edit": titleKey = "F4 Edit"
        case "file.copy": titleKey = "F5 Copy"
        case "file.move": titleKey = "F6 Move"
        case "file.createFolder": titleKey = "F7 New Folder"
        case "file.trash": titleKey = "F8 Delete"
        default:
            let title = id == "application.quit" ? String(localized: "Quit", comment: "Function-key bar label.") : fallback
            guard let binding = dispatcher.effectiveBindings(for: id).first(where: { $0.scope == .pane || $0.scope == .application }),
                  let menu = AppKitKeyBindingAdapter.menuEquivalent(for: binding) else { return title }
            return "\(Self.displayModifiers(menu.modifiers))\(Self.displayKey(binding.key)) \(title)"
        }
        return String(localized: String.LocalizationValue(titleKey))
    }

    func menuTooltip(for id: CommandID, title: String) -> String {
        guard registry.command(id: id) != nil,
              let binding = dispatcher.effectiveBindings(for: id).first,
              let translated = AppKitKeyBindingAdapter.menuEquivalent(for: binding) else { return title }
        return "\(title) (\(Self.displayModifiers(translated.modifiers))\(Self.displayKey(binding.key)))"
    }

    private func addCommands(in menu: NSMenu, menuPath: [String]) {
        let commands = registry.commands.filter { $0.menuPath == menuPath && $0.surfaces.contains(.menu) }
        var previousCategory: CommandCategory?
        for definition in commands {
            if definition.isDynamicMenuEntry { continue }
            if let previousCategory, previousCategory != definition.category, !menu.items.isEmpty {
                menu.addItem(.separator())
            }
            let item: NSMenuItem
            if definition.isMenuGroup {
                item = NSMenuItem(title: Self.localizedTitle(definition), action: nil, keyEquivalent: "")
                item.representedObject = definition.id.rawValue
                let submenu = NSMenu(title: Self.localizedTitle(definition))
                item.submenu = submenu
                menu.addItem(item)
                menuItems[definition.id, default: []].append(item)
                addCommands(in: submenu, menuPath: definition.menuPath + [definition.titleKey])
            } else {
                item = NSMenuItem(title: Self.localizedTitle(definition), action: #selector(CommandDispatcher.dispatchMenuItem(_:)), keyEquivalent: "")
                item.target = dispatcher
                item.representedObject = definition.id.rawValue
                item.toolTip = Self.localizedTitle(definition)
                menu.addItem(item)
                menuItems[definition.id, default: []].append(item)
            }
            previousCategory = definition.category
        }
    }

    private func applyBindings(for definition: CommandDefinition, to item: NSMenuItem) {
        if let state = stateProvider(definition.id) { item.state = state }
        item.isEnabled = definition.isMenuGroup || dispatcher.isAvailable(definition.id)
        let effective = dispatcher.effectiveBindings(for: definition.id)
        guard let binding = effective.first(where: { $0.scope == .application || $0.scope == .pane }),
              let equivalent = AppKitKeyBindingAdapter.menuEquivalent(for: binding) else {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
            item.toolTip = Self.localizedTitle(definition)
            return
        }
        item.keyEquivalent = equivalent.key
        item.keyEquivalentModifierMask = equivalent.modifiers
        let shortcut = "\(Self.displayModifiers(equivalent.modifiers))\(Self.displayKey(binding.key))"
        item.toolTip = String.localizedStringWithFormat(
            String(localized: "%1$@ (%2$@)"), Self.localizedTitle(definition), shortcut
        )
    }

    private static func localizedTitle(_ definition: CommandDefinition) -> String {
        String(localized: String.LocalizationValue(definition.titleKey), comment: "Built-in command title shown in menus and command search.")
    }

    private static func localizedMenuTitle(_ key: String) -> String {
        switch key {
        case "App": String(localized: "App", comment: "Application menu title.")
        case "File": String(localized: "File", comment: "File menu title.")
        case "Edit": String(localized: "Edit", comment: "Edit menu title.")
        case "Navigate": String(localized: "Navigate", comment: "Navigation menu title.")
        case "View": String(localized: "View", comment: "View menu title.")
        case "Files": String(localized: "Files", comment: "Files menu title.")
        case "Commands": String(localized: "Commands", comment: "Commands menu title.")
        case "Mark": String(localized: "Mark", comment: "Mark menu title.")
        case "Window": String(localized: "Window", comment: "Window menu title.")
        default: key
        }
    }

    private static func displayModifiers(_ modifiers: NSEvent.ModifierFlags) -> String {
        var value = ""
        if modifiers.contains(.control) { value += "⌃" }
        if modifiers.contains(.option) { value += "⌥" }
        if modifiers.contains(.shift) { value += "⇧" }
        if modifiers.contains(.command) { value += "⌘" }
        if modifiers.contains(.function) { value += "fn " }
        return value
    }

    private static func displayKey(_ key: KeyCode) -> String {
        switch key {
        case .character(let value): value.uppercased()
        case .function(let number): "F\(number)"
        case .keypadDigit(let number): String(localized: "Keypad \(number)", comment: "Key name in a keyboard shortcut.")
        case .keypadPlus: String(localized: "Keypad +", comment: "Key name in a keyboard shortcut.")
        case .keypadMinus: String(localized: "Keypad −", comment: "Key name in a keyboard shortcut.")
        case .keypadMultiply: String(localized: "Keypad *", comment: "Key name in a keyboard shortcut.")
        case .insert: String(localized: "Insert", comment: "Key name in a keyboard shortcut.")
        case .help: String(localized: "Help", comment: "Key name in a keyboard shortcut.")
        case .returnKey: String(localized: "Return", comment: "Key name in a keyboard shortcut.")
        case .keypadEnter: String(localized: "Enter", comment: "Key name in a keyboard shortcut.")
        case .deleteBackward: String(localized: "Delete", comment: "Key name in a keyboard shortcut.")
        case .forwardDelete: String(localized: "Forward Delete", comment: "Key name in a keyboard shortcut.")
        case .space: String(localized: "Space", comment: "Key name in a keyboard shortcut.")
        case .tab: String(localized: "Tab", comment: "Key name in a keyboard shortcut.")
        case .escape: String(localized: "Esc", comment: "Key name in a keyboard shortcut.")
        case .arrow(.left): "←"
        case .arrow(.right): "→"
        case .arrow(.up): "↑"
        case .arrow(.down): "↓"
        case .pageUp: String(localized: "Page Up", comment: "Key name in a keyboard shortcut.")
        case .pageDown: String(localized: "Page Down", comment: "Key name in a keyboard shortcut.")
        }
    }
}
