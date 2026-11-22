import AppKit
import WscommanderCore

@MainActor
public protocol UserCommandContextProvider: AnyObject {
    func userCommandParameters() -> UserCommandParameters?
}

@MainActor
public final class UserCommandBarViewController: NSViewController {
    private let commandDispatcher: CommandDispatcher
    private let applicationLauncher: any ExternalApplicationLaunching
    private let store: UserCommandsStore
    private var commands = try! UserCommands()
    private let stack = NSStackView()
    private var editor: UserCommandEditorWindowController?
    private var commandLoad: Task<UserCommands, Never>?
    private var generation = 0
    public weak var contextProvider: (any UserCommandContextProvider)?
    public var onInternalCommand: ((String) -> Void)?
    var onDirectCopy: ((String, UserCommandParameters) -> Void)?
    public var onStatus: ((String) -> Void)?
    public var onCommandsChanged: ((Bool) -> Void)?
    public var hasCommands: Bool { !commands.entries.isEmpty }

    init(storeURL: URL = UserCommandBarViewController.defaultStoreURL,
         commandDispatcher: CommandDispatcher, applicationLauncher: any ExternalApplicationLaunching) {
        self.commandDispatcher = commandDispatcher
        self.applicationLauncher = applicationLauncher
        store = UserCommandsStore(url: storeURL)
        super.init(nibName: nil, bundle: nil)
        reload()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    public nonisolated static var defaultStoreURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Wscommander", isDirectory: true).appendingPathComponent("usercommands.json")
    }
    public override func loadView() {
        let root = NSView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .gravityAreas
        stack.spacing = 8
        let configure = NSButton(title: String(localized: "Edit buttons…", comment: "Open the user command button editor."), target: self, action: #selector(configureCommands))
        configure.bezelStyle = .rounded
        configure.setAccessibilityLabel(String(localized: "Edit user command buttons", comment: "Accessibility label for editing user command buttons."))
        configure.setAccessibilityIdentifier("edit-user-command-buttons")
        let row = NSStackView(views: [stack, configure])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 2, left: 8, bottom: 2, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            row.topAnchor.constraint(equalTo: root.topAnchor),
            row.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        view = root
        render()
    }
    public func reload() {
        generation += 1; let current = generation; let store = self.store
        let load = Task.detached(priority: .utility) { (try? store.load()) ?? (try! UserCommands()) }
        commandLoad = load
        Task { [weak self] in
            let loaded = await load.value
            guard let self, self.generation == current else { return }
            self.commandLoad = nil
            self.commands = loaded
            self.render()
        }
    }

    func captureDirectCopyPaths() -> (() async -> [String])? {
        if let commandLoad {
            return { Self.directCopyPaths(in: await commandLoad.value) }
        }
        let paths = Self.directCopyPaths(in: commands)
        return paths.isEmpty ? nil : { paths }
    }

    private static func directCopyPaths(in commands: UserCommands) -> [String] {
        commands.entries.compactMap { entry in
            if case .directSMBCopy(let path) = entry.kind { return path }
            return nil
        }
    }
    private func render() {
        guard isViewLoaded else { return }
        stack.setViews([], in: .leading)
        for command in commands.entries {
            let image = NSImage(systemSymbolName: command.symbolName.isEmpty ? "play.fill" : command.symbolName, accessibilityDescription: command.title)
            let button = NSButton(image: image ?? NSImage(), target: self, action: #selector(runCommand(_:)))
            button.setAccessibilityRole(.button)
            button.identifier = NSUserInterfaceItemIdentifier("user-command-\(command.id.uuidString)"); button.setAccessibilityIdentifier("user-command-\(command.id.uuidString)")
            button.bezelStyle = .texturedRounded; button.toolTip = command.title; button.setAccessibilityLabel(command.title); button.setAccessibilityHelp(Self.accessibilityDescription(for: command.kind))
            stack.addArrangedSubview(button)
        }
        onCommandsChanged?(hasCommands)

    }
    @objc private func configureCommands() {
        guard let parent = view.window else { return }
        let controller = UserCommandEditorWindowController(store: store, commandDispatcher: commandDispatcher)
        controller.onSaved = { [weak self] in self?.reload() }
        editor = controller
        parent.beginSheet(controller.window!) { [weak self] _ in self?.editor = nil }
    }
    @objc private func runCommand(_ sender: NSButton) {
        let identifierPrefix = "user-command-"
        guard let rawIdentifier = sender.identifier?.rawValue,
              rawIdentifier.hasPrefix(identifierPrefix),
              let id = UUID(uuidString: String(rawIdentifier.dropFirst(identifierPrefix.count))),
              let entry = commands.entries.first(where: { $0.id == id }) else { return }
        let providedContext = contextProvider?.userCommandParameters()
        if case .directSMBCopy(let routePath) = entry.kind {
            guard let providedContext, providedContext.targetPath != nil, !providedContext.selectedPaths.isEmpty else {
                onStatus?(String(localized: "Direct Copy requires two mounted SMB panes and selected source items."))
                return
            }
            onDirectCopy?(routePath, providedContext)
            return
        }
        var tokens = Self.parameterTokens(in: entry.parameterTemplate)
        if case .shell(let command) = entry.kind { tokens.formUnion(Self.parameterTokens(in: command)) }
        if !tokens.isEmpty {
            guard let providedContext else {
                onStatus?(String(localized: "Command parameters require a local pane context.", comment: "User command status."))
                return
            }
            guard !tokens.contains(where: { Self.isParameterUnavailable($0, in: providedContext) }) else {
                onStatus?(String(localized: "One or more requested parameters are unavailable for the active pane selection.", comment: "User command status."))
                return
            }
        }
        if case .openApplication = entry.kind {
            guard let providedContext, !providedContext.selectedPaths.isEmpty else {
                onStatus?(String(localized: "Select local files before opening an application.", comment: "User command status."))
                return
            }
        }
        let context = providedContext ?? UserCommandParameters()
        let parameters = UserCommands.expandParameters(in: entry.parameterTemplate, using: context)
        switch entry.kind {
        case .shell(let raw):
            let command = UserCommands.expandParameters(in: raw, using: context)
            let working = entry.startInPath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? context.sourcePath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.homeDirectoryForCurrentUser
            Task { [weak self] in
                do {
                    let result = try await CommandLineInterpreter.execute(command: command + (parameters.isEmpty ? "" : " " + parameters), workingDirectory: working)
                    let output = [result.standardOutput, result.standardError].filter { !$0.isEmpty }.joined(separator: "\n")
                    await MainActor.run { self?.onStatus?(output.isEmpty ? String(localized: "Exit status: \(result.exitStatus)", comment: "User command shell result status.") : String(localized: "\(output)\nExit status: \(result.exitStatus)", comment: "User command shell result status.")) }
                } catch {
                    await MainActor.run { self?.onStatus?(error.localizedDescription) }
                }
            }
        case .openApplication(let bundlePath):
            let appURL = URL(fileURLWithPath: bundlePath, isDirectory: true)
            let urls = context.selectedPaths.map { URL(fileURLWithPath: $0) }
            applicationLauncher.open(urls, withApplicationAt: appURL) { [weak self] error in
                if let error { DispatchQueue.main.async { self?.onStatus?(String(localized: "Could not open application: \(error.localizedDescription)", comment: "User command status.")) } }
            }
        case .internalCommand(let identifier): onInternalCommand?(identifier)
        case .directSMBCopy: break // Handled before expanding shell parameters.
        }
    }
    private static func parameterTokens(in template: String) -> Set<Character> {
        var tokens = Set<Character>()
        var iterator = template.makeIterator()
        while let character = iterator.next() {
            guard character == "%", let token = iterator.next() else { continue }
            if "PTNnESF".contains(token) { tokens.insert(token) }
        }
        return tokens
    }
    private static func isParameterUnavailable(_ token: Character, in parameters: UserCommandParameters) -> Bool {
        switch token {
        case "P": return parameters.sourcePath == nil
        case "T": return parameters.targetPath == nil
        case "N", "n", "E": return parameters.currentFileName == nil
        case "S": return parameters.selectedNames.isEmpty
        case "F": return parameters.selectedPaths.isEmpty
        default: return false
        }
    }
    private static func accessibilityDescription(for kind: UserCommandKind) -> String {
        switch kind {
        case .shell: return String(localized: "Run shell command", comment: "Accessibility help for a shell user command button.")
        case .openApplication: return String(localized: "Open selection in application", comment: "Accessibility help for an application user command button.")
        case .internalCommand(let identifier): return String(localized: "Run internal command \(identifier)", comment: "Accessibility help for an internal user command button.")
        case .directSMBCopy: return String(localized: "Copy selected files directly from the configured source Mac to the destination SMB mount.")
        }
    }
}

@MainActor
private final class UserCommandEditorWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let store: UserCommandsStore
    private let commandDispatcher: CommandDispatcher
    private let table = NSTableView()
    private var entries: [UserCommandEntry] = []
    private var loading = true
    private var persistenceGeneration = 0
    private let persistenceQueue = DispatchQueue(label: "io.wsagency.Wscommander.user-command-store", qos: .utility)
    private var activeForm: UserCommandEditWindowController?
    var onSaved: (() -> Void)?

    init(store: UserCommandsStore, commandDispatcher: CommandDispatcher) {
        self.store = store
        self.commandDispatcher = commandDispatcher
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 390),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = String(localized: "Button Bar Commands", comment: "User command button editor window title.")
        super.init(window: window)
        buildUI()
        load()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    private func buildUI() {
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.documentView = table
        for (id, title, width) in [("title", String(localized: "Title", comment: "User command table column."), 150.0), ("symbol", String(localized: "SF Symbol", comment: "User command table column for the SF Symbol name."), 130.0), ("kind", String(localized: "Action", comment: "User command table column for action type."), 320.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id)); column.title = title; column.width = width; table.addTableColumn(column)
        }
        table.dataSource = self; table.delegate = self; table.allowsMultipleSelection = false; table.setAccessibilityLabel(String(localized: "Button bar commands", comment: "Accessibility label for the user command table."))
        let add = button(String(localized: "Add", comment: "Add a user command."), #selector(addCommand)), edit = button(String(localized: "Edit…", comment: "Edit the selected user command."), #selector(editCommand)), remove = button(String(localized: "Remove", comment: "Remove the selected user command."), #selector(removeCommand)), up = button(String(localized: "Move Up", comment: "Move the selected user command earlier."), #selector(moveCommandUp)), down = button(String(localized: "Move Down", comment: "Move the selected user command later."), #selector(moveCommandDown)), done = button(String(localized: "Done", comment: "Close the user command editor."), #selector(closeWindow))
        let bar = NSStackView(views: [add, edit, remove, up, down, NSView(), done]); bar.orientation = .horizontal; bar.spacing = 7
        let root = NSStackView(views: [scroll, bar]); root.orientation = .vertical; root.spacing = 9; root.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12); window?.contentView = root
        window?.initialFirstResponder = table
        table.nextKeyView = add
        add.nextKeyView = edit
        edit.nextKeyView = remove
        remove.nextKeyView = up
        up.nextKeyView = down
        down.nextKeyView = done
        done.nextKeyView = table
    }
    private func button(_ title: String, _ action: Selector) -> NSButton { let b = NSButton(title: title, target: self, action: action); b.bezelStyle = .rounded; return b }
    private func load() { let store = self.store; DispatchQueue.global(qos: .utility).async { [weak self] in let loaded = (try? store.load())?.entries ?? []; DispatchQueue.main.async { guard let self else { return }; self.entries = loaded; self.loading = false; self.table.reloadData() } } }
    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }
    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard entries.indices.contains(row), let id = tableColumn?.identifier.rawValue else { return nil }; let entry = entries[row]
        switch id {
        case "title": return entry.title
        case "symbol": return entry.symbolName
        case "kind":
            switch entry.kind {
            case .shell(let command): return String(localized: "Shell: \(command)", comment: "User command row displaying the configured shell command.")
            case .openApplication(let path): return String(localized: "Application: \(path)", comment: "User command row displaying the application path.")
            case .internalCommand(let name): return String(localized: "Internal: \(name)", comment: "User command row displaying the internal command identifier.")
            case .directSMBCopy(let path): return String(localized: "Direct Copy: \(path)")
            }
        default: return nil
        }
    }
    @objc private func addCommand() { edit(nil) }
    @objc private func editCommand() { guard entries.indices.contains(table.selectedRow) else { return }; edit(table.selectedRow) }
    private func edit(_ row: Int?) {
        let existing = row.map { entries[$0] }
        let form = UserCommandEditWindowController(entry: existing, commandDispatcher: commandDispatcher) { [weak self] result in
            guard let self else { return }
            if let row { self.entries[row] = result } else { self.entries.append(result) }
            self.table.reloadData(); self.persist()
        }
        form.onClose = { [weak self] in self?.activeForm = nil }
        activeForm = form
        window?.beginSheet(form.window!) { _ in }
    }
    @objc private func removeCommand() { let row = table.selectedRow; guard entries.indices.contains(row) else { return }; entries.remove(at: row); table.reloadData(); persist() }
    @objc private func moveCommandUp() { moveSelected(by: -1) }
    @objc private func moveCommandDown() { moveSelected(by: 1) }
    private func moveSelected(by offset: Int) { let source = table.selectedRow; let target = source + offset; guard entries.indices.contains(source), entries.indices.contains(target) else { return }; let entry = entries.remove(at: source); entries.insert(entry, at: target); table.reloadData(); table.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false); persist() }
    private func persist() {
        guard !loading, let value = try? UserCommands(entries: entries) else { return }; persistenceGeneration += 1; let current = persistenceGeneration; let store = self.store
        persistenceQueue.async { [weak self] in do { try store.save(value); DispatchQueue.main.async { guard let self, self.persistenceGeneration == current else { return }; self.onSaved?() } } catch { DispatchQueue.main.async { NSSound.beep() } } }
    }
    @objc private func closeWindow() {
        guard let window else { return }
        if let parent = window.sheetParent { parent.endSheet(window) }
        else { window.close() }
    }
}

@MainActor
protocol UserCommandDialogCommandTarget: AnyObject {
    func saveUserCommand()
    func cancelUserCommand()
}

@MainActor
private final class UserCommandEditWindowController: NSWindowController, UserCommandDialogCommandTarget {
    private let titleField = NSTextField(string: "")
    private let symbolField = NSTextField(string: "play.fill")
    private let kind = NSPopUpButton()
    private let commandField = NSTextField(string: "")
    private let parametersField = NSTextField(string: "")
    private let startPathField = NSTextField(string: "")
    private var existing: UserCommandEntry?
    private let commandDispatcher: CommandDispatcher
    private let completion: (UserCommandEntry) -> Void
    var onClose: (() -> Void)?
    init(entry: UserCommandEntry?, commandDispatcher: CommandDispatcher,
         completion: @escaping (UserCommandEntry) -> Void) {
        existing = entry
        self.commandDispatcher = commandDispatcher
        self.completion = completion
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 330),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = entry == nil ? String(localized: "Add Button Command", comment: "Window title for creating a user command button.") : String(localized: "Edit Button Command", comment: "Window title for editing a user command button.")
        super.init(window: window)
        buildUI()
        populate(entry)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    private func buildUI() {
        kind.addItems(withTitles: [String(localized: "Shell command", comment: "User command action that runs a shell command."), String(localized: "Open application", comment: "User command action that opens an application."), String(localized: "Internal command", comment: "User command action that invokes an application command."), String(localized: "Direct Copy (SMB)")])
        kind.target = self
        kind.action = #selector(updateActionFields)
        let fields: [(String, NSView)] = [(String(localized: "Title", comment: "Label for the user command title field."), titleField), (String(localized: "SF Symbol", comment: "Label for the SF Symbol field."), symbolField), (String(localized: "Action", comment: "Label for the user command action type."), kind), (String(localized: "Command / path / identifier", comment: "Label for the command or application path field."), commandField), (String(localized: "Parameter template", comment: "Label for the parameter template field."), parametersField), (String(localized: "Start in path (optional)", comment: "Label for the optional working directory field."), startPathField)]
        for (label, control) in fields { control.setAccessibilityLabel(label) }
        let grid = NSGridView(views: fields.map { [NSTextField(labelWithString: $0.0), $0.1] }); grid.rowSpacing = 9; grid.columnSpacing = 10
        let save = NSButton(title: String(localized: "Save", comment: "Save a user command."), target: self, action: #selector(dispatchSave))
        let cancel = NSButton(title: String(localized: "Cancel", comment: "Cancel editing a user command."), target: self, action: #selector(dispatchCancel))
        applyShortcut(for: "userCommandEditor.save", to: save)
        applyShortcut(for: "userCommandEditor.cancel", to: cancel)
        let buttons = NSStackView(views: [NSView(), cancel, save]); buttons.orientation = .horizontal; buttons.spacing = 8
        let root = NSStackView(views: [grid, buttons]); root.orientation = .vertical; root.spacing = 12; root.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14); window?.contentView = root
        window?.initialFirstResponder = titleField
        titleField.nextKeyView = symbolField
        symbolField.nextKeyView = kind
        kind.nextKeyView = commandField
        commandField.nextKeyView = parametersField
        parametersField.nextKeyView = startPathField
        startPathField.nextKeyView = cancel
        cancel.nextKeyView = save
        save.nextKeyView = titleField
        window?.defaultButtonCell = save.cell as? NSButtonCell
        cancel.keyEquivalent = "\u{1b}"
    }
    private func applyShortcut(for id: CommandID, to button: NSButton) {
        guard let binding = commandDispatcher.effectiveBindings(for: id).first(where: { $0.scope == .textEditing }),
              let equivalent = AppKitKeyBindingAdapter.menuEquivalent(for: binding) else { return }
        button.keyEquivalent = equivalent.key
        button.keyEquivalentModifierMask = equivalent.modifiers
    }
    private func populate(_ entry: UserCommandEntry?) {
        guard let entry else { return }; titleField.stringValue = entry.title; symbolField.stringValue = entry.symbolName; parametersField.stringValue = entry.parameterTemplate; startPathField.stringValue = entry.startInPath ?? ""
        switch entry.kind {
        case .shell(let value): kind.selectItem(at: 0); commandField.stringValue = value
        case .openApplication(let value): kind.selectItem(at: 1); commandField.stringValue = value
        case .internalCommand(let value): kind.selectItem(at: 2); commandField.stringValue = value
        case .directSMBCopy(let path): kind.selectItem(at: 3); commandField.stringValue = path
        }
        updateActionFields()
    }
    @objc private func updateActionFields() {
        let direct = kind.indexOfSelectedItem == 3
        commandField.placeholderString = direct ? String(localized: "Path to Direct Copy route JSON") : nil
        parametersField.isEnabled = !direct
        startPathField.isEnabled = !direct
    }
    @objc private func dispatchSave() { _ = commandDispatcher.invoke("userCommandEditor.save", sender: self) }
    @objc private func dispatchCancel() { _ = commandDispatcher.invoke("userCommandEditor.cancel", sender: self) }
    func saveUserCommand() {
        guard !titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            NSSound.beep()
            return
        }
        let action: UserCommandKind
        switch kind.indexOfSelectedItem {
        case 0: action = .shell(command: commandField.stringValue)
        case 1: action = .openApplication(bundlePath: commandField.stringValue)
        case 3:
            let routePath = commandField.stringValue as NSString
            guard routePath.expandingTildeInPath.hasPrefix("/") else {
                NSSound.beep()
                window?.makeFirstResponder(commandField)
                return
            }
            action = .directSMBCopy(routePath: routePath as String)
        default: action = .internalCommand(identifier: commandField.stringValue)
        }
        let direct = kind.indexOfSelectedItem == 3
        let result = UserCommandEntry(id: existing?.id ?? UUID(), title: titleField.stringValue,
                                      symbolName: symbolField.stringValue, kind: action,
                                      parameterTemplate: direct ? "" : parametersField.stringValue,
                                      startInPath: direct || startPathField.stringValue.isEmpty ? nil : startPathField.stringValue)
        completion(result)
        finish()
    }
    func cancelUserCommand() { finish() }
    private func finish() { guard let window else { return }; if let parent = window.sheetParent { parent.endSheet(window) }; window.close(); onClose?() }
}
