import AppKit
import WscommanderCore

@MainActor
final class CommandMenuBuilder {
    static let menuOrder = ["App", "File", "Edit", "Navigate", "View", "Files", "Commands", "Mark", "Window"]

    private let registry: CommandRegistry
    private let dispatcher: CommandDispatcher
    private let settings: SettingsCoordinator
    private var notificationToken: NSObjectProtocol?
    private(set) var menuItems: [CommandID: [NSMenuItem]] = [:]

    init(registry: CommandRegistry, dispatcher: CommandDispatcher, settings: SettingsCoordinator) {
        self.registry = registry
        self.dispatcher = dispatcher
        self.settings = settings
        notificationToken = NotificationCenter.default.addObserver(
            forName: SettingsCoordinator.didChangeNotification, object: settings, queue: .main
        ) { [weak self] notification in
            Task { @MainActor [weak self] in
                guard let changed = notification.userInfo?["changedKeys"] as? Set<SettingsChangedKey>,
                      changed.contains(.keyboardPreset) || changed.contains(.keyBindings) else { return }
                self?.refreshBindings()
            }
        }
    }

    func buildMainMenu() -> NSMenu {
        menuItems.removeAll(keepingCapacity: true)
        let mainMenu = NSMenu()
        for title in Self.menuOrder {
            let rootItem = NSMenuItem()
            let submenu = NSMenu(title: title)
            rootItem.submenu = submenu
            mainMenu.addItem(rootItem)
            addCommands(in: submenu, menuPath: [title])
        }
        refreshBindings()
        return mainMenu
    }

    func refreshBindings() {
        for definition in registry.commands {
            guard let items = menuItems[definition.id] else { continue }
            for item in items { applyBindings(for: definition, to: item) }
        }
    }

    func functionKeyLabel(for id: CommandID, fallback: String) -> String {
        guard let binding = dispatcher.effectiveBindings(for: id).first(where: { $0.scope == .pane || $0.scope == .application }),
              let menu = AppKitKeyBindingAdapter.menuEquivalent(for: binding) else { return fallback }
        return "\(Self.displayModifiers(menu.modifiers))\(Self.displayKey(binding.key)) \(fallback)"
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
            if let previousCategory, previousCategory != definition.category, !menu.items.isEmpty {
                menu.addItem(.separator())
            }
            let item = NSMenuItem(title: Self.localizedTitle(definition), action: #selector(CommandDispatcher.dispatchMenuItem(_:)), keyEquivalent: "")
            item.target = dispatcher
            item.representedObject = definition.id.rawValue
            item.toolTip = Self.localizedTitle(definition)
            menu.addItem(item)
            menuItems[definition.id, default: []].append(item)
            previousCategory = definition.category
        }
    }

    private func applyBindings(for definition: CommandDefinition, to item: NSMenuItem) {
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
        item.toolTip = "\(Self.localizedTitle(definition)) (\(Self.displayModifiers(equivalent.modifiers))\(Self.displayKey(binding.key)))"
    }

    private static func localizedTitle(_ definition: CommandDefinition) -> String {
        String(localized: String.LocalizationValue(definition.titleKey))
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
        case .keypadDigit(let number): "Keypad \(number)"
        case .keypadPlus: "Keypad +"
        case .keypadMinus: "Keypad −"
        case .keypadMultiply: "Keypad *"
        case .insert: "Insert"
        case .help: "Help"
        case .returnKey: "Return"
        case .keypadEnter: "Enter"
        case .deleteBackward: "Delete"
        case .forwardDelete: "Forward Delete"
        case .space: "Space"
        case .tab: "Tab"
        case .escape: "Esc"
        case .arrow(.left): "←"
        case .arrow(.right): "→"
        case .arrow(.up): "↑"
        case .arrow(.down): "↓"
        case .pageUp: "Page Up"
        case .pageDown: "Page Down"
        }
    }
}
