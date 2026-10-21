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
    private var generation = 0
    public weak var contextProvider: (any UserCommandContextProvider)?
    public var onInternalCommand: ((String) -> Void)?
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
        let configure = NSButton(title: "Edit buttons…", target: self, action: #selector(configureCommands))
        configure.bezelStyle = .rounded
        configure.setAccessibilityLabel("Edit user command buttons")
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
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let loaded = (try? store.load()) ?? (try! UserCommands())
            DispatchQueue.main.async { guard let self, self.generation == current else { return }; self.commands = loaded; self.render() }
        }
    }
    private func render() {
        guard isViewLoaded else { return }
        stack.setViews([], in: .leading)
        for command in commands.entries {
            let image = NSImage(systemSymbolName: command.symbolName.isEmpty ? "play.fill" : command.symbolName, accessibilityDescription: command.title)
            let button = NSButton(image: image ?? NSImage(), target: self, action: #selector(runCommand(_:)))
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
        var tokens = Self.parameterTokens(in: entry.parameterTemplate)
        if case .shell(let command) = entry.kind { tokens.formUnion(Self.parameterTokens(in: command)) }
        if !tokens.isEmpty {
            guard let providedContext else {
                onStatus?("Command parameters require a local pane context.")
                return
            }
            guard !tokens.contains(where: { Self.isParameterUnavailable($0, in: providedContext) }) else {
                onStatus?("One or more requested parameters are unavailable for the active pane selection.")
                return
            }
        }
        if case .openApplication = entry.kind {
            guard let providedContext, !providedContext.selectedPaths.isEmpty else {
                onStatus?("Select local files before opening an application.")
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
                    await MainActor.run { self?.onStatus?(output.isEmpty ? "Exit status: \(result.exitStatus)" : "\(output)\nExit status: \(result.exitStatus)") }
                } catch {
                    await MainActor.run { self?.onStatus?(error.localizedDescription) }
                }
            }
        case .openApplication(let bundlePath):
            let appURL = URL(fileURLWithPath: bundlePath, isDirectory: true)
            let urls = context.selectedPaths.map { URL(fileURLWithPath: $0) }
            applicationLauncher.open(urls, withApplicationAt: appURL) { [weak self] error in
                if let error { DispatchQueue.main.async { self?.onStatus?("Could not open application: \(error.localizedDescription)") } }
            }
        case .internalCommand(let identifier): onInternalCommand?(identifier)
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
        switch kind { case .shell: return "Run shell command"; case .openApplication: return "Open selection in application"; case .internalCommand(let identifier): return "Run internal command \(identifier)" }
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
        window.title = "Button Bar Commands"
        super.init(window: window)
        buildUI()
        load()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    private func buildUI() {
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.documentView = table
        for (id, title, width) in [("title", "Title", 150.0), ("symbol", "SF Symbol", 130.0), ("kind", "Action", 320.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id)); column.title = title; column.width = width; table.addTableColumn(column)
        }
        table.dataSource = self; table.delegate = self; table.allowsMultipleSelection = false; table.setAccessibilityLabel("Button bar commands")
        let add = button("Add", #selector(addCommand)), edit = button("Edit…", #selector(editCommand)), remove = button("Remove", #selector(removeCommand)), up = button("Move Up", #selector(moveCommandUp)), down = button("Move Down", #selector(moveCommandDown)), done = button("Done", #selector(closeWindow))
        let bar = NSStackView(views: [add, edit, remove, up, down, NSView(), done]); bar.orientation = .horizontal; bar.spacing = 7
        let root = NSStackView(views: [scroll, bar]); root.orientation = .vertical; root.spacing = 9; root.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12); window?.contentView = root
    }
    private func button(_ title: String, _ action: Selector) -> NSButton { let b = NSButton(title: title, target: self, action: action); b.bezelStyle = .rounded; return b }
    private func load() { let store = self.store; DispatchQueue.global(qos: .utility).async { [weak self] in let loaded = (try? store.load())?.entries ?? []; DispatchQueue.main.async { guard let self else { return }; self.entries = loaded; self.loading = false; self.table.reloadData() } } }
    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }
    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard entries.indices.contains(row), let id = tableColumn?.identifier.rawValue else { return nil }; let entry = entries[row]
        switch id { case "title": return entry.title; case "symbol": return entry.symbolName; case "kind": switch entry.kind { case .shell(let command): return "Shell: \(command)"; case .openApplication(let path): return "Application: \(path)"; case .internalCommand(let name): return "Internal: \(name)" }; default: return nil }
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
        window.title = entry == nil ? "Add Button Command" : "Edit Button Command"
        super.init(window: window)
        buildUI()
        populate(entry)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    private func buildUI() {
        kind.addItems(withTitles: ["Shell command", "Open application", "Internal command"])
        let fields: [(String, NSView)] = [("Title", titleField), ("SF Symbol", symbolField), ("Action", kind), ("Command / path / identifier", commandField), ("Parameter template", parametersField), ("Start in path (optional)", startPathField)]
        let grid = NSGridView(views: fields.map { [NSTextField(labelWithString: $0.0), $0.1] }); grid.rowSpacing = 9; grid.columnSpacing = 10
        let save = NSButton(title: "Save", target: self, action: #selector(dispatchSave))
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(dispatchCancel))
        applyShortcut(for: "userCommandEditor.save", to: save)
        applyShortcut(for: "userCommandEditor.cancel", to: cancel)
        let buttons = NSStackView(views: [NSView(), cancel, save]); buttons.orientation = .horizontal; buttons.spacing = 8
        let root = NSStackView(views: [grid, buttons]); root.orientation = .vertical; root.spacing = 12; root.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14); window?.contentView = root
    }
    private func applyShortcut(for id: CommandID, to button: NSButton) {
        guard let binding = commandDispatcher.effectiveBindings(for: id).first(where: { $0.scope == .textEditing }),
              let equivalent = AppKitKeyBindingAdapter.menuEquivalent(for: binding) else { return }
        button.keyEquivalent = equivalent.key
        button.keyEquivalentModifierMask = equivalent.modifiers
    }
    private func populate(_ entry: UserCommandEntry?) {
        guard let entry else { return }; titleField.stringValue = entry.title; symbolField.stringValue = entry.symbolName; parametersField.stringValue = entry.parameterTemplate; startPathField.stringValue = entry.startInPath ?? ""
        switch entry.kind { case .shell(let value): kind.selectItem(at: 0); commandField.stringValue = value; case .openApplication(let value): kind.selectItem(at: 1); commandField.stringValue = value; case .internalCommand(let value): kind.selectItem(at: 2); commandField.stringValue = value }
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
        default: action = .internalCommand(identifier: commandField.stringValue)
        }
        let result = UserCommandEntry(id: existing?.id ?? UUID(), title: titleField.stringValue,
                                      symbolName: symbolField.stringValue, kind: action,
                                      parameterTemplate: parametersField.stringValue,
                                      startInPath: startPathField.stringValue.isEmpty ? nil : startPathField.stringValue)
        completion(result)
        finish()
    }
    func cancelUserCommand() { finish() }
    private func finish() { guard let window else { return }; if let parent = window.sheetParent { parent.endSheet(window) }; window.close(); onClose?() }
}
