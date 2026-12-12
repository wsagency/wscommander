import Foundation

public struct CommandID: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ value: String) { rawValue = value }
    public init(stringLiteral value: String) { rawValue = value }
    public var description: String { rawValue }
}

public enum CommandCategory: String, Codable, CaseIterable, Sendable {
    case file, edit, navigation, pane, view, mark, search, remote, operations, utilities, settings, window, lister
}

public enum CommandSurface: String, Codable, CaseIterable, Sendable {
    case menu, functionBar, toolbar, buttonBar, palette
}

public enum PaneLocationKind: String, Codable, Sendable {
    case local, archive, remote
}

public struct CommandAvailabilityContext: Sendable {
    public let locationKind: PaneLocationKind?
    public let capabilities: PaneCapabilities
    public let selectionCount: Int
    public let ubiquitousSelectionCount: Int
    public let otherPaneLocationKind: PaneLocationKind?

    public init(locationKind: PaneLocationKind? = nil, capabilities: PaneCapabilities = [],
                selectionCount: Int = 0, ubiquitousSelectionCount: Int = 0,
                otherPaneLocationKind: PaneLocationKind? = nil) {
        self.locationKind = locationKind
        self.capabilities = capabilities
        self.selectionCount = selectionCount
        self.ubiquitousSelectionCount = ubiquitousSelectionCount
        self.otherPaneLocationKind = otherPaneLocationKind
    }
}

public struct CommandAvailabilityResult: Equatable, Sendable {
    public let isAvailable: Bool
    public let reasonCode: String?

    public init(isAvailable: Bool, reasonCode: String? = nil) {
        self.isAvailable = isAvailable
        self.reasonCode = reasonCode
    }
}

public enum CommandAvailability: Equatable, Sendable {
    case always
    case requiresPaneCapabilities(PaneCapabilities)
    case localPane
    case localSelection(minimumCount: Int)
    case editableSelection
    case ubiquitousSelection(minimumCount: Int)
    case selection(minimumCount: Int)
    case localOtherPane
    case localBothPanes

    public func evaluate(_ context: CommandAvailabilityContext) -> CommandAvailabilityResult {
        switch self {
        case .always:
            return CommandAvailabilityResult(isAvailable: true)
        case .requiresPaneCapabilities(let required):
            let missing = required.subtracting(context.capabilities)
            return CommandAvailabilityResult(isAvailable: missing.isEmpty,
                                             reasonCode: missing.isEmpty ? nil : "pane.capabilityUnavailable")
        case .localPane:
            let available = context.locationKind == .local
            return CommandAvailabilityResult(isAvailable: available, reasonCode: available ? nil : "pane.localRequired")
        case .editableSelection:
            if context.locationKind == .local { return CommandAvailability.localSelection(minimumCount: 1).evaluate(context) }
            let available = context.locationKind == .remote && context.selectionCount == 1 && context.capabilities.contains(.write)
            return CommandAvailabilityResult(isAvailable: available, reasonCode: available ? nil : "pane.capabilityUnavailable")
        case .localSelection(let minimumCount):
            let available = context.locationKind == .local && context.selectionCount >= minimumCount
            let reason = context.locationKind != .local ? "selection.localRequired" : "selection.required"
            return CommandAvailabilityResult(isAvailable: available, reasonCode: available ? nil : reason)
        case .selection(let minimumCount):
            let available = context.selectionCount >= minimumCount
            return CommandAvailabilityResult(isAvailable: available, reasonCode: available ? nil : "selection.required")
        case .ubiquitousSelection(let minimumCount):
            let available = context.selectionCount >= minimumCount
                && context.ubiquitousSelectionCount == context.selectionCount
            return CommandAvailabilityResult(isAvailable: available, reasonCode: available ? nil : "selection.ubiquitousRequired")
        case .localOtherPane:
            let available = context.otherPaneLocationKind == .local
            return CommandAvailabilityResult(isAvailable: available, reasonCode: available ? nil : "pane.otherLocalRequired")
        case .localBothPanes:
            let available = context.locationKind == .local && context.otherPaneLocationKind == .local
            return CommandAvailabilityResult(isAvailable: available, reasonCode: available ? nil : "pane.bothLocalRequired")
        }
    }
}
public enum BuiltInToolbarItem: Equatable, Sendable {
    case command(CommandID)
    case paneViewModes
}


public struct CommandDefinition: Equatable, Sendable, Identifiable {
    public let id: CommandID
    /// English localization key/default; AppKit callers resolve it through String(localized:).
    public let titleKey: String
    public let category: CommandCategory
    public let surfaces: Set<CommandSurface>
    public let menuPath: [String]
    public let defaultBindings: [KeyBindingPreset: [KeyBinding]]
    public let availability: CommandAvailability
    public let isMenuGroup: Bool
    public let isDynamicMenuEntry: Bool
    public let functionBarIdentifier: String?
    public let symbolName: String?

    public init(id: CommandID, titleKey: String, category: CommandCategory,
                surfaces: Set<CommandSurface>, menuPath: [String] = [],
                defaultBindings: [KeyBindingPreset: [KeyBinding]] = [:],
                availability: CommandAvailability = .always,
                isMenuGroup: Bool = false, isDynamicMenuEntry: Bool = false,
                functionBarIdentifier: String? = nil, symbolName: String? = nil) {
        self.id = id
        self.titleKey = titleKey
        self.category = category
        self.surfaces = surfaces
        self.menuPath = menuPath
        self.defaultBindings = defaultBindings
        self.availability = availability
        self.isMenuGroup = isMenuGroup
        self.isDynamicMenuEntry = isDynamicMenuEntry
        self.functionBarIdentifier = functionBarIdentifier
        self.symbolName = symbolName
    }

    public var idString: String { id.rawValue }
    public func bindings(for preset: KeyBindingPreset) -> [KeyBinding] {
        defaultBindings[preset] ?? defaultBindings[.totalCommander] ?? []
    }
}

public enum CommandRegistryError: Error, LocalizedError, Equatable, Sendable {
    case duplicateIdentifier(CommandID)
    case emptyIdentifier

    public var errorDescription: String? {
        switch self {
        case .duplicateIdentifier(let id): String(localized: "Duplicate command identifier: \(id.rawValue)", bundle: .main, comment: "Error raised when a command identifier is duplicated.")
        case .emptyIdentifier: String(localized: "Command identifiers cannot be empty.", bundle: .main, comment: "Error raised when a command identifier is empty.")
        }
    }
}

public struct CommandRegistry: Sendable {
    public let commands: [CommandDefinition]
    private let index: [CommandID: Int]

    public init(definitions: [CommandDefinition]) throws {
        var index: [CommandID: Int] = [:]
        index.reserveCapacity(definitions.count)
        for (position, definition) in definitions.enumerated() {
            guard !definition.id.rawValue.isEmpty else { throw CommandRegistryError.emptyIdentifier }
            guard index.updateValue(position, forKey: definition.id) == nil else {
                throw CommandRegistryError.duplicateIdentifier(definition.id)
            }
        }
        commands = definitions
        self.index = index
    }

    public func command(id: CommandID) -> CommandDefinition? {
        guard let position = index[id] else { return nil }
        return commands[position]
    }

    public func command(id: String) -> CommandDefinition? { command(id: CommandID(id)) }
    public func contains(_ id: CommandID) -> Bool { index[id] != nil }
}

public enum BuiltInCommands {
    public static let menuOrder = ["App", "File", "Edit", "Navigate", "View", "Files", "Commands", "Mark", "Window", "Help"]
    public static let functionBarOrder: [CommandID] = [
        "file.inspect", "file.edit", "file.copy", "file.move", "file.createFolder", "file.trash", "application.quit"
    ]
    public static let toolbarOrder: [BuiltInToolbarItem] = [
        .command("navigation.back"), .command("navigation.forward"), .command("navigation.refresh"),
        .paneViewModes, .command("pane.newTab"), .command("search.find"), .command("file.batchRename"),
        .command("window.showOperations"), .command("view.toggleHiddenFiles"), .command("pane.swap")
    ]
    public static let toolbarViewModesIdentifier = "pane.viewModes"
    public static let toolbarViewModeCommandIDs: [CommandID] = ["view.modeFull", "view.modeBrief", "view.modeThumbnails"]
    private typealias Definition = CommandDefinition
    private static let app: Set<CommandSurface> = [.menu, .palette]
    private static let pane: Set<CommandSurface> = [.menu, .palette]
    private static let fbar: Set<CommandSurface> = [.menu, .functionBar, .palette]
    private static let keyScope = BindingScope.pane

    private static func key(_ code: KeyCode, _ modifiers: KeyModifiers = [], _ scope: BindingScope = keyScope) -> KeyBinding {
        KeyBinding(key: code, modifiers: modifiers, scope: scope)
    }

    private static func command(_ id: String, _ title: String, _ category: CommandCategory,
                                _ surfaces: Set<CommandSurface> = pane, menu: [String] = [],
                                tc: [KeyBinding] = [], mac: [KeyBinding]? = nil,
                                availability: CommandAvailability = .always,
                                isMenuGroup: Bool = false, isDynamicMenuEntry: Bool = false,
                                functionBarIdentifier: String? = nil,
                                symbolName: String? = nil) -> Definition {
        var defaults: [KeyBindingPreset: [KeyBinding]] = [.totalCommander: tc]
        if let mac { defaults[.macOSStandard] = mac }
        return Definition(id: CommandID(id), titleKey: title, category: category, surfaces: surfaces,
                          menuPath: menu, defaultBindings: defaults, availability: availability,
                          isMenuGroup: isMenuGroup, isDynamicMenuEntry: isDynamicMenuEntry,
                          functionBarIdentifier: functionBarIdentifier, symbolName: symbolName)
    }
    public static let definitions: [CommandDefinition] = [
        command("application.about", "About WS Commander", .window, app, menu: ["App"]),
        command("application.onboarding", "Welcome & Setup…", .window, app, menu: ["App"]),
        command("application.checkForUpdates", "Check for Updates…", .window, app, menu: ["App"]),
        command("application.quit", "Quit WS Commander", .window, [.menu, .functionBar, .palette], menu: ["App"], tc: [key(.character("q"), [.command]), key(.function(4), [.option])], mac: [key(.character("q"), [.command]), key(.function(4), [.option])], functionBarIdentifier: "exit"),
        command("navigation.openLocation", "Open Location…", .navigation, app, menu: ["File"], tc: [key(.character("l"), [.command, .shift])], mac: [key(.character("l"), [.command, .shift])]),
        command("navigation.openHotlist", "Directory Hotlist", .navigation, app, menu: ["File"], tc: [key(.character("d"), [.control])]),
        command("search.find", "Find…", .search, [.menu, .toolbar, .palette], menu: ["File"], tc: [key(.character("f"), [.command])], mac: [key(.character("f"), [.command])], symbolName: "magnifyingglass"),
        command("net.connectServer", "Connect to Server…", .remote, app, menu: ["File"], tc: [key(.character("k"), [.control])], mac: [key(.character("k"), [.control])], symbolName: "network"),
        command("net.disconnect", "Disconnect Network Volume", .remote, app, menu: ["File"], availability: .localPane),
        command("remote.connect", "Connect to Remote…", .remote, app, menu: ["File"], tc: [key(.character("f"), [.control])]),
        command("remote.connectSaved", "Connect to Saved Remote…", .remote, app, menu: ["File"], tc: [key(.character("n"), [.control])]),
        command("remote.disconnect", "Disconnect Remote", .remote, app, menu: ["File"]),
        command("file.copy", "Copy to Other Pane", .file, fbar, menu: ["File"], tc: [key(.function(5))], availability: .selection(minimumCount: 1), functionBarIdentifier: "f5"),
        command("file.move", "Move to Other Pane", .file, fbar, menu: ["File"], tc: [key(.function(6))], availability: .selection(minimumCount: 1), functionBarIdentifier: "f6"),
        command("file.downloadNow", "Download Now", .file, app, menu: ["File"],
                availability: .ubiquitousSelection(minimumCount: 1)),
        command("file.removeDownload", "Remove Download…", .file, app, menu: ["File"],
                availability: .ubiquitousSelection(minimumCount: 1)),
        command("archive.pack", "Pack…", .file, fbar, menu: ["File"], tc: [key(.function(5), [.option])], availability: .localSelection(minimumCount: 1)),
        command("archive.unpack", "Unpack…", .file, app, menu: ["File"], tc: [key(.function(9), [.option])], availability: .localSelection(minimumCount: 1)),
        command("file.rename", "Rename…", .file, app, menu: ["File"], tc: [key(.function(2))], availability: .requiresPaneCapabilities([.rename])),
        command("file.renameInPlace", "Rename in Place…", .file, app, menu: ["File"], tc: [key(.function(6), [.shift])], availability: .requiresPaneCapabilities([.rename])),
        command("file.batchRename", "Batch Rename…", .file, [.menu, .toolbar, .palette], menu: ["File"], tc: [key(.character("m"), [.command, .shift])], mac: [key(.character("m"), [.command, .shift])], availability: .localSelection(minimumCount: 1), symbolName: "pencil"),
        command("file.undoLastBatchRename", "Undo Last Multi-Rename", .file, app, menu: ["File"], availability: .localPane),
        command("file.inspect", "Inspect Selected File…", .file, fbar, menu: ["File"], tc: [key(.function(3))], availability: .selection(minimumCount: 1), functionBarIdentifier: "f3"),
        command("file.openAsText", "Open as Text", .file, app, menu: ["File"], availability: .localSelection(minimumCount: 1)),
        command("file.createFolder", "New Folder…", .file, fbar, menu: ["File"], tc: [key(.function(7))], availability: .requiresPaneCapabilities([.create]), functionBarIdentifier: "f7"),
        command("file.trash", "Delete Selection", .file, fbar, menu: ["File"], tc: [key(.function(8)), key(.deleteBackward, [.command])], mac: [key(.character("\u{7f}"), [.command])], availability: .requiresPaneCapabilities([.delete]), functionBarIdentifier: "f8"),
        command("file.deletePermanently", "Delete Permanently…", .file, [.menu, .palette], menu: ["File"],
                tc: [key(.function(8), [.shift])],
                mac: [key(.deleteBackward, [.option, .command])],
                availability: .requiresPaneCapabilities([.delete])),
        command("file.edit", "Edit Selected File", .file, fbar, menu: ["File"], tc: [key(.function(4))], availability: .editableSelection, functionBarIdentifier: "f4"),
        command("file.forceEditAsText", "Force Edit as Text", .file, app, menu: ["File"], availability: .localSelection(minimumCount: 1)),
        command("file.newTextFile", "New Text File…", .file, [.menu, .palette], menu: ["File"],
                tc: [key(.function(4), [.shift])], availability: .requiresPaneCapabilities([.create])),
        command("file.revealFinder", "Reveal in Finder", .file, app, menu: ["File"], availability: .localSelection(minimumCount: 1)),
        command("file.openTerminal", "Open in Terminal", .file, app, menu: ["File"], availability: .localPane),
        command("file.share", "Share…", .file, app, menu: ["File"], availability: .localSelection(minimumCount: 1)),
        command("pane.newTab", "New Tab", .pane, [.menu, .toolbar, .palette], menu: ["File"], tc: [key(.character("t"), [.command])], mac: [key(.character("t"), [.command])], symbolName: "plus.square"),
        command("pane.closeTab", "Close Tab", .pane, app, menu: ["File"], tc: [key(.character("w"), [.command, .option])]),
        command("window.close", "Close Window", .window, app, menu: ["File"], tc: [key(.character("w"), [.command])], mac: [key(.character("w"), [.command])]),
        command("edit.undo", "Undo", .edit, app, menu: ["Edit"], tc: [key(.character("z"), [.command])], mac: [key(.character("z"), [.command])]),
        command("edit.redo", "Redo", .edit, app, menu: ["Edit"], tc: [key(.character("z"), [.command, .shift])], mac: [key(.character("z"), [.command, .shift])]),
        command("file.cutClipboard", "Cut Files", .edit, app, menu: ["Edit"], tc: [key(.character("x"), [.command])], mac: [key(.character("x"), [.command])]),
        command("file.copyClipboard", "Copy Files", .edit, app, menu: ["Edit"], tc: [key(.character("c"), [.command])], mac: [key(.character("c"), [.command])]),
        command("file.pasteClipboard", "Paste Files", .edit, app, menu: ["Edit"], tc: [key(.character("v"), [.command])], mac: [key(.character("v"), [.command])]),
        command("file.pasteMove", "Paste-Move", .edit, app, menu: ["Edit"], tc: [key(.character("v"), [.command, .option])]),
        command("pane.selectAll", "Select All", .edit, app, menu: ["Edit"], tc: [key(.character("a"), [.command])], mac: [key(.character("a"), [.command])]),
        command("pane.deselectAll", "Deselect All", .edit, app, menu: ["Edit"], tc: [key(.character("a"), [.command, .shift])], mac: [key(.character("a"), [.command, .shift])]),
        command("pane.selectGroup", "Select Group…", .mark, app, menu: ["Edit"], tc: [key(.character("="), [.command]), key(.keypadPlus)]),
        command("pane.unselectGroup", "Unselect Group…", .mark, app, menu: ["Edit"], tc: [key(.character("-"), [.command]), key(.keypadMinus)]),
        command("navigation.back", "Back", .navigation, [.menu, .toolbar, .palette], menu: ["Navigate"], tc: [key(.character("["), [.command])], mac: [key(.character("["), [.command])], symbolName: "chevron.left"),
        command("navigation.forward", "Forward", .navigation, [.menu, .toolbar, .palette], menu: ["Navigate"], tc: [key(.character("]"), [.command])], mac: [key(.character("]"), [.command])], symbolName: "chevron.right"),
        command("navigation.goParent", "Go to Parent", .navigation, [.menu, .buttonBar, .palette], menu: ["Navigate"], tc: [key(.deleteBackward), key(.arrow(.up), [.command])]),
        command("navigation.goHome", "Go Home", .navigation, [.menu, .buttonBar, .palette], menu: ["Navigate"], tc: [key(.character("h"), [.command, .shift])]),
        command("pane.leftVolumeMenu", "Left Drive List", .pane, [.menu, .palette], menu: ["Navigate"],
                tc: [key(.function(1), [.option])], mac: [key(.function(1), [.option])]),
        command("pane.rightVolumeMenu", "Right Drive List", .pane, [.menu, .palette], menu: ["Navigate"],
                tc: [key(.function(2), [.option])], mac: [key(.function(2), [.option])]),
        command("navigation.refresh", "Refresh", .navigation, [.menu, .toolbar, .buttonBar, .palette], menu: ["Navigate"], tc: [key(.character("r"), [.command])], mac: [key(.character("r"), [.command])], symbolName: "arrow.clockwise"),
        command("pane.swap", "Swap Panes", .pane, [.menu, .toolbar, .palette], menu: ["Navigate"], tc: [key(.character("u"), [.command])], symbolName: "arrow.left.arrow.right"),
        command("pane.targetEqualsSource", "Target = Source", .pane, app, menu: ["Navigate"], tc: [key(.character("s"), [.command, .option])]),
        command("pane.nextTab", "Next Tab", .pane, app, menu: ["Navigate"], tc: [key(.arrow(.right), [.command, .option])]),
        command("pane.previousTab", "Previous Tab", .pane, app, menu: ["Navigate"], tc: [key(.arrow(.left), [.command, .option])]),
        command("pane.openDirectoryInNewTab", "Open Directory in New Tab", .pane, app, menu: ["Navigate"], tc: [key(.arrow(.up), [.control])]),
        command("pane.openDirectoryInOtherPaneTab", "Open Directory in Other Pane Tab", .pane, app, menu: ["Navigate"], tc: [key(.arrow(.up), [.control, .shift])]),
        command("view.toggleHiddenFiles", "Show Hidden Files", .view, [.menu, .toolbar, .palette], menu: ["View"], tc: [key(.character("."), [.command, .shift])], symbolName: "eye"),
        command("view.gitReview", "Git Review", .view, app, menu: ["View"]),
        command("view.toggleDirectoryTree", "Toggle Directory Tree", .view, [.menu, .buttonBar, .palette], menu: ["View"], tc: [key(.function(8), [.control])], availability: .localPane),
        command("view.toggleCommandOutput", "Show Command Output", .view, app, menu: ["View"], tc: [key(.character("o"), [.control])]),
        command("view.chooseDirectoryFromTree", "Choose Directory from Tree…", .view, app, menu: ["View"], tc: [key(.function(10), [.option])], availability: .localPane),
        command("view.toggleUserCommandBar", "Show User Command Bar", .view, app, menu: ["View"]),
        command("view.toggleFunctionBar", "Show Function Key Bar", .view, app, menu: ["View"]),
        command("view.toggleCommandLine", "Show Command Line", .view, app, menu: ["View"]),
        command("view.modeFull", "Full View", .view, [.menu, .toolbar, .palette], menu: ["View"], tc: [key(.character("1"), [.command, .option])]),
        command("view.modeBrief", "Brief View", .view, [.menu, .toolbar, .palette], menu: ["View"], tc: [key(.character("2"), [.command, .option])]),
        command("view.modeThumbnails", "Thumbnails", .view, [.menu, .toolbar, .palette], menu: ["View"], tc: [key(.character("3"), [.command, .option])]),
        command("view.themeMenu", "Theme", .view, [.menu], menu: ["View"], isMenuGroup: true),
        command("view.branch", "Branch View", .view, app, menu: ["View"], tc: [key(.character("b"), [.command, .option])], availability: .localPane),
        command("view.branchSelectedDirectories", "Branch View (Selected Directories)", .view, app, menu: ["View"], tc: [key(.character("b"), [.command, .option, .shift])], availability: .localSelection(minimumCount: 1)),
        command("view.cancelBranchListing", "Cancel Branch Listing", .view, [.palette], tc: [key(.escape, [], .pane)]),
        command("pane.cursorLeft", "Move Cursor Left", .pane, [.palette], tc: [key(.arrow(.left), [], .paneBrief), key(.arrow(.left), [.shift], .paneBrief), key(.arrow(.left), [.command], .paneBrief)]),
        command("pane.cursorRight", "Move Cursor Right", .pane, [.palette], tc: [key(.arrow(.right), [], .paneBrief), key(.arrow(.right), [.shift], .paneBrief), key(.arrow(.right), [.command], .paneBrief)]),
        command("pane.cursorUp", "Move Cursor Up", .pane, [.palette], tc: [key(.arrow(.up), [], .paneBrief), key(.arrow(.up), [.shift], .paneBrief), key(.arrow(.up), [.command], .paneBrief)]),
        command("pane.cursorDown", "Move Cursor Down", .pane, [.palette], tc: [key(.arrow(.down), [], .paneBrief), key(.arrow(.down), [.shift], .paneBrief), key(.arrow(.down), [.command], .paneBrief)]),
        command("view.quickLook", "Quick Look", .view, app, menu: ["View"], tc: [key(.space)]),
        command("view.quickViewPane", "Quick View Pane", .view, app, menu: ["View"], tc: [key(.character("q"), [.command, .option])]),
        command("view.sortAscending", "Sort by Name (A–Z)", .view, app, menu: ["View"]),
        command("view.sortDescending", "Sort by Name (Z–A)", .view, app, menu: ["View"]),
        command("utility.splitFile", "Split File…", .utilities, app, menu: ["Files"]),
        command("utility.combineFiles", "Combine Files…", .utilities, app, menu: ["Files"]),
        command("utility.createChecksums", "Create Checksum Files…", .utilities, app, menu: ["Files"]),
        command("utility.verifyChecksums", "Verify Checksums…", .utilities, app, menu: ["Files"]),
        command("utility.compareContent", "Compare by Content…", .utilities, app, menu: ["Files"], tc: [key(.character("d"), [.command, .option])]),
        command("utility.changeAttributes", "Change Attributes…", .utilities, app, menu: ["Files"], tc: [key(.character("a"), [.command, .option])]),
        command("utility.createSymbolicLink", "Create Symbolic Link…", .utilities, app, menu: ["Files"]),
        command("utility.createHardLink", "Create Hard Link…", .utilities, app, menu: ["Files"]),
        command("utility.encodeFile", "Encode File…", .utilities, app, menu: ["Files"]),
        command("utility.decodeFile", "Decode File…", .utilities, app, menu: ["Files"]),
        command("utility.synchronizeDirectories", "Synchronize Directories…", .utilities, app, menu: ["Commands"]),
        command("utility.findDuplicates", "Find Duplicate Files…", .utilities, app, menu: ["Commands"]),
        command("utility.uninstallApplication", "Uninstall Application…", .utilities, app, menu: ["Commands"]),
        command("utility.safeCleaner", "Safe Cleaner & Project Purge…", .utilities, app, menu: ["Commands"]),
        command("navigation.hotlistMenu", "Directory Hotlist", .navigation, [.menu], menu: ["Commands"], isMenuGroup: true),
        command("mark.copyNames", "Copy Names", .mark, app, menu: ["Mark"]),
        command("mark.copyPaths", "Copy Full Paths", .mark, app, menu: ["Mark"]),
        command("mark.copyDetails", "Copy Names with Details", .mark, app, menu: ["Mark"]),
        command("mark.saveSelection", "Save Selection…", .mark, app, menu: ["Mark"]),
        command("mark.loadSelection", "Load Selection…", .mark, app, menu: ["Mark"]),
        command("mark.restoreClipboardSelection", "Restore Selection from Clipboard", .mark, app, menu: ["Mark"]),
        command("mark.compareDirectories", "Compare Directories", .mark, app, menu: ["Mark"], tc: [key(.function(2), [.shift])], availability: .localBothPanes),
        command("mark.showOnlySelected", "Show Only Selected", .mark, app, menu: ["Mark"]),
        command("mark.restoreView", "Restore View", .mark, app, menu: ["Mark"]),
        command("navigation.hotlistEntry", "Open Hotlist Location", .navigation, [.menu, .palette],
                menu: ["Commands", "Directory Hotlist"], isDynamicMenuEntry: true),
        command("navigation.hotlistAddCurrent", "Add Current Directory…", .navigation, [.menu, .palette],
                menu: ["Commands", "Directory Hotlist"], isDynamicMenuEntry: true),
        command("navigation.hotlistConfigure", "Configure…", .navigation, [.menu, .palette],
                menu: ["Commands", "Directory Hotlist"], isDynamicMenuEntry: true),
        command("pane.switch", "Switch Panes", .pane, [.palette], tc: [key(.tab)]),
        command("pane.focusTabs", "Focus Pane Tabs", .pane, [.menu, .palette], menu: ["Navigate"],
                tc: [key(.character("t"), [.control, .shift])],
                mac: [key(.character("t"), [.control, .shift])]),
        command("pane.open", "Open Selected Entry", .pane, [.palette], tc: [key(.returnKey), key(.keypadEnter)]),
        command("pane.markCurrent", "Mark Current Entry", .mark, [.palette], tc: [key(.insert), key(.help)]),
        command("pane.invertSelection", "Invert Selection", .mark, [.palette], tc: [key(.keypadMultiply)]),
        command("pane.quickSearch", "Quick Search", .pane, [.palette]),
        command("search.openResult", "Open Search Result", .search, [.palette], tc: [key(.returnKey, [], .search), key(.keypadEnter, [], .search)]),
        command("settings.open", "Settings…", .settings, app, menu: ["App"], tc: [key(.character(","), [.command])], mac: [key(.character(","), [.command])]),
        command("commandPalette.show", "Show Command Palette", .settings, [.menu], menu: ["Navigate"], tc: [key(.character("k"), [.command]), key(.character("p"), [.command, .shift])], mac: [key(.character("k"), [.command]), key(.character("p"), [.command, .shift])]),
        command("commandPalette.execute", "Run Selected Command", .settings, [], tc: [key(.returnKey, [], .palette)]),
        command("commandPalette.cancel", "Close Command Palette", .settings, [], tc: [key(.escape, [], .palette)]),
        command("window.showOperations", "Show/Hide Operations", .window, [.menu, .toolbar, .palette], menu: ["Window"],
                tc: [key(.character("o"), [.command, .shift])],
                mac: [key(.character("o"), [.command, .shift])], symbolName: "list.bullet.rectangle"),
        command("lister.close", "Close Inspector", .lister, [.palette], tc: [key(.escape, [], .lister)]),
        command("lister.nextFile", "Next File", .lister, [.palette], tc: [key(.character("n"), [], .lister)]),
        command("lister.previousFile", "Previous File", .lister, [.palette], tc: [key(.character("p"), [], .lister)]),
        command("lister.toggleWrap", "Toggle Word Wrap", .lister, [.palette], tc: [key(.character("w"), [], .lister)], mac: [key(.character("w"), [], .lister)]),
        command("lister.find", "Find in Inspector", .lister, [.palette], tc: [key(.character("f"), [.command], .lister), key(.function(7), [], .lister)], mac: [key(.character("f"), [.command], .lister), key(.function(7), [], .lister)]),
        command("lister.findNext", "Find Next in Inspector", .lister, [.palette], tc: [key(.character("g"), [.command], .lister), key(.function(3), [], .lister)], mac: [key(.character("g"), [.command], .lister), key(.function(3), [], .lister)]),
        command("lister.findPrevious", "Find Previous in Inspector", .lister, [.palette], tc: [key(.character("g"), [.command, .shift], .lister), key(.function(3), [.shift], .lister)], mac: [key(.character("g"), [.command, .shift], .lister), key(.function(3), [.shift], .lister)]),
        command("lister.goToOffset", "Go to Line or Byte Offset", .lister, [.palette], tc: [key(.character("l"), [.command], .lister)], mac: [key(.character("l"), [.command], .lister)]),
        command("lister.pageDown", "Next Inspector Page", .lister, [.palette], tc: [key(.pageDown, [], .lister)]),
        command("lister.pageUp", "Previous Inspector Page", .lister, [.palette], tc: [key(.pageUp, [], .lister)]),
        command("lister.modeText", "Inspector Text Mode", .lister, [.palette], tc: [key(.character("1"), [], .lister)]),
        command("lister.modeHex", "Inspector Hex Mode", .lister, [.palette], tc: [key(.character("2"), [], .lister)]),
        command("lister.modeImage", "Inspector Image Mode", .lister, [.palette], tc: [key(.character("3"), [], .lister)]),
        command("lister.modePreview", "Inspector Preview Mode", .lister, [.palette], tc: [key(.character("4"), [], .lister)]),
        command("lister.modeWeb", "Inspector Web Mode", .lister, [.palette], tc: [key(.character("5"), [], .lister)], mac: [key(.character("5"), [], .lister)]),
        command("lister.imageActualSize", "Actual Image Size", .lister, [.palette], tc: [key(.character("a"), [], .lister)]),
        command("lister.imageFit", "Fit Image", .lister, [.palette], tc: [key(.character("f"), [], .lister)]),
        command("lister.imageZoomIn", "Zoom Image In", .lister, [.palette], tc: [key(.character("+"), [], .lister), key(.character("="), [], .lister)]),
        command("lister.imageZoomOut", "Zoom Image Out", .lister, [.palette], tc: [key(.character("-"), [], .lister)]),
        command("lister.fontIncrease", "Increase Inspector Text Size", .lister, [.palette], tc: [key(.character("+"), [.command], .lister), key(.character("="), [.command], .lister)], mac: [key(.character("+"), [.command], .lister), key(.character("="), [.command], .lister)]),
        command("lister.fontDecrease", "Decrease Inspector Text Size", .lister, [.palette], tc: [key(.character("-"), [.command], .lister)], mac: [key(.character("-"), [.command], .lister)]),
        command("lister.fontReset", "Reset Inspector Text Size", .lister, [.palette], tc: [key(.character("0"), [.command], .lister)], mac: [key(.character("0"), [.command], .lister)]),
        command("lister.reload", "Reload Inspector File", .lister, [.palette], tc: [key(.character("r"), [.command], .lister)], mac: [key(.character("r"), [.command], .lister)]),
        command("commandLine.historyPrevious", "Previous Command", .navigation, [.palette], tc: [key(.arrow(.up), [], .commandLine)]),
        command("commandLine.historyNext", "Next Command", .navigation, [.palette], tc: [key(.arrow(.down), [], .commandLine)]),
        command("commandLine.execute", "Run Command", .navigation, [.palette], tc: [key(.returnKey, [], .commandLine)]),
        command("commandLine.cancel", "Return Focus to Pane", .navigation, [.palette], tc: [key(.escape, [], .commandLine)]),
        command("commandLine.insertCurrentName", "Insert Selected File Name", .navigation, [.palette], tc: [key(.returnKey, [.command], .commandLine), key(.returnKey, [.control], .commandLine)]),
        command("commandLine.insertCurrentPath", "Insert Selected File Path", .navigation, [.palette], tc: [key(.returnKey, [.control, .shift], .commandLine)]),
        command("commandLine.focus", "Focus Command Line", .navigation, [.menu, .palette], menu: ["Navigate"],
                tc: [key(.character("l"), [.control])],
                mac: [key(.character("l"), [.control])]),
        command("directoryChooser.choose", "Choose Directory", .navigation, [], tc: [key(.returnKey, [], .directoryChooser)]),
        command("directoryChooser.cancel", "Cancel Directory Choice", .navigation, [], tc: [key(.escape, [], .directoryChooser)]),
        command("userCommandEditor.save", "Save User Command", .utilities, [], tc: [key(.returnKey, [], .textEditing)]),
        command("userCommandEditor.cancel", "Cancel User Command Editing", .utilities, [], tc: [key(.escape, [], .textEditing)]),
        command("help.open", "WS Commander Help", .window, app, menu: ["Help"],
                tc: [key(.character("?"), [.command]), key(.function(1))],
                mac: [key(.character("?"), [.command]), key(.function(1))]),
        command("help.keyboardShortcuts", "Keyboard Shortcuts Reference", .window, app, menu: ["Help"]),
        command("help.onlineDocs", "Online Documentation", .window, app, menu: ["Help"]),
        command("help.mcpGuide", "MCP & AI Agent Guide", .window, app, menu: ["Help"]),
        command("help.reportIssue", "Report an Issue on GitHub…", .window, app, menu: ["Help"]),
        command("help.releaseNotes", "Release Notes", .window, app, menu: ["Help"])
    ]
}
