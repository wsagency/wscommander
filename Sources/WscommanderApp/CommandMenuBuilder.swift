import AppKit
import WscommanderCore

@MainActor
final class CommandMenuBuilder: NSObject, NSMenuDelegate {

    private let registry: CommandRegistry
    private let dispatcher: CommandDispatcher
    private let stateProvider: @MainActor (CommandID) -> NSControl.StateValue?
    private(set) var menuItems: [CommandID: [NSMenuItem]] = [:]
    private(set) var helpMenu: NSMenu?
    private var usesTextEditBindings = false

    init(registry: CommandRegistry, dispatcher: CommandDispatcher,
         stateProvider: @escaping @MainActor (CommandID) -> NSControl.StateValue? = { _ in nil }) {
        self.registry = registry
        self.dispatcher = dispatcher
        self.stateProvider = stateProvider
    }

    func buildMainMenu() -> NSMenu {
        menuItems.removeAll(keepingCapacity: true)
        helpMenu = nil
        let mainMenu = CommandMainMenu()
        mainMenu.routeKeyEquivalent = { [weak self] event in
            guard let self else { return false }
            let window = event.window ?? dispatcher.menuKeyWindow()
            let editing = FocusedTextEditing(in: window)
            refreshEditBindings(usesText: editing != nil)
            // Resolve native keys before any registry menu item can match a custom binding.
            return editing?.performKeyEquivalent(event) == true
        }
        for title in BuiltInCommands.menuOrder {
            let rootItem = NSMenuItem()
            let submenu = NSMenu(title: Self.localizedMenuTitle(title))
            if title == "Edit" || title == "Commands" { submenu.delegate = self }
            if title == "Help" { helpMenu = submenu }
            rootItem.submenu = submenu
            mainMenu.addItem(rootItem)
            addCommands(in: submenu, menuPath: [title])
        }
        refreshBindings()
        return mainMenu
    }
    func menuItem(for id: CommandID) -> NSMenuItem? { menuItems[id]?.first }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if let sync = menuItem(for: "utility.synchronizeDirectories"), sync.menu === menu {
            let identifier = NSUserInterfaceItemIdentifier("sync-profiles")
            menu.items.filter { $0.identifier == identifier }.forEach { menu.removeItem($0) }
            let profiles = (try? SyncServices.store.profiles()) ?? []
            let remotes = (try? SyncServices.store.remoteProfiles()) ?? []
            if !profiles.isEmpty || !remotes.isEmpty {
                let title = String(localized: "Saved sync profiles")
                let group = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                group.identifier = identifier
                let submenu = NSMenu(title: title)
                group.submenu = submenu
                for profile in profiles {
                    let item = submenu.addItem(withTitle: profile.name, action: #selector(CommandDispatcher.dispatchMenuItem(_:)), keyEquivalent: "")
                    item.target = dispatcher
                    item.toolTip = String(localized: "Left") + " " + profile.left.path + "\n" + String(localized: "Right") + " " + profile.right.path
                    item.representedObject = CommandMenuInvocation(commandID: "utility.synchronizeDirectories", payload: profile.id)
                }
                if !profiles.isEmpty && !remotes.isEmpty { submenu.addItem(.separator()) }
                for profile in remotes {
                    let item = submenu.addItem(withTitle: String(localized: "Remote") + " · " + profile.name,
                                               action: #selector(CommandDispatcher.dispatchMenuItem(_:)), keyEquivalent: "")
                    item.target = dispatcher
                    let direction = profile.direction == .upload ? String(localized: "Upload to server") : String(localized: "Download to Mac")
                    item.toolTip = direction + "\n" + String(localized: "Mac") + " " + profile.localPath + "\n" + String(localized: "Remote") + " " + profile.remotePath
                    item.representedObject = CommandMenuInvocation(commandID: "utility.synchronizeDirectories", payload: profile)
                }
                menu.insertItem(group, at: menu.index(of: sync) + 1)
            }
        }
        refreshEditBindings(usesText: FocusedTextEditing(in: dispatcher.menuKeyWindow()) != nil)
    }

    private func refreshEditBindings(usesText: Bool) {
        guard usesTextEditBindings != usesText else { return }
        usesTextEditBindings = usesText
        for (id, items) in menuItems where TextEditAction.sharesEditMenuItem(with: id) {
            guard let definition = registry.command(id: id) else { continue }
            for item in items { applyBindings(for: definition, to: item) }
        }
    }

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
            if (previousCategory != nil && previousCategory != definition.category) || definition.id == "help.onlineDocs",
               !menu.items.isEmpty {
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
                let action = TextEditAction.sharesEditMenuItem(with: definition.id)
                    ? #selector(CommandDispatcher.dispatchEditMenuItem(_:))
                    : #selector(CommandDispatcher.dispatchMenuItem(_:))
                item = NSMenuItem(title: Self.localizedTitle(definition), action: action, keyEquivalent: "")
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
        let isEditItem = item.action == #selector(CommandDispatcher.dispatchEditMenuItem(_:))
        let useTextBinding = isEditItem && usesTextEditBindings
        let textAction = useTextBinding ? TextEditAction(rawValue: definition.id.rawValue) : nil
        let title = textAction?.title ?? Self.localizedTitle(definition)
        if isEditItem { item.title = title }
        let binding = useTextBinding ? textAction.map { KeyBinding(key: $0.key, modifiers: .command, scope: .textEditing) }
            : dispatcher.effectiveBindings(for: definition.id).first { $0.scope == .application || $0.scope == .pane }
        guard let binding, let equivalent = AppKitKeyBindingAdapter.menuEquivalent(for: binding) else {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
            item.toolTip = title
            return
        }
        // AppKit matches a lowercase letter before Shift, even with Shift in the mask.
        // Distinguish a customized ⇧⌘C from ⌘C when the latter is assigned to another command.
        let shiftedKey = equivalent.key.uppercased()
        item.keyEquivalent = isEditItem && equivalent.modifiers.contains(.shift) && shiftedKey.count == 1
            ? shiftedKey : equivalent.key
        item.keyEquivalentModifierMask = equivalent.modifiers
        let shortcut = "\(Self.displayModifiers(equivalent.modifiers))\(Self.displayKey(binding.key))"
        item.toolTip = String.localizedStringWithFormat(
            String(localized: "%1$@ (%2$@)"), title, shortcut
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
        case "Help": String(localized: "Help", comment: "Help menu title.")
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

@MainActor
private final class CommandMainMenu: NSMenu {
    var routeKeyEquivalent: ((NSEvent) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if routeKeyEquivalent?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}
