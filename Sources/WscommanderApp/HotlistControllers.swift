import AppKit
import WscommanderCore
import WscommanderViewerUI

@MainActor
public final class HotlistMenuController: NSObject, NSMenuDelegate {
    private let store: DirectoryHotlistStore
    private let currentDirectory: () -> URL?
    private var hotlist = try! DirectoryHotlist()
    private var editor: HotlistEditorWindowController?
    private weak var commandDispatcher: CommandDispatcher?

    public init(storeURL: URL = HotlistMenuController.defaultStoreURL, currentDirectory: @escaping () -> URL?) {
        self.store = DirectoryHotlistStore(url: storeURL)
        self.currentDirectory = currentDirectory
        super.init()
        reload()
    }

    public nonisolated static var defaultStoreURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Wscommander", isDirectory: true).appendingPathComponent("hotlist.json")
    }

    func makeMenu(dispatcher: CommandDispatcher) -> NSMenu {
        commandDispatcher = dispatcher
        let menu = NSMenu(title: String(localized: "Directory Hotlist", comment: "Directory hotlist menu title."))
        menu.delegate = self
        rebuild(menu)
        return menu
    }

    public func menuNeedsUpdate(_ menu: NSMenu) { reload { [weak self, weak menu] in if let menu { self?.rebuild(menu) } } }

    private func reload(completion: (() -> Void)? = nil) {
        let store = self.store
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let value = (try? store.load()) ?? (try! DirectoryHotlist())
            DispatchQueue.main.async { guard let self else { return }; self.hotlist = value; completion?() }
        }
    }

    private func rebuild(_ menu: NSMenu) {
        guard let commandDispatcher else { return }
        menu.removeAllItems()
        let allVolumes = NetworkVolumeMounter.mountedVolumes()
        let hostCache = NetworkVolumeHostCache()
        hostCache.record(volumes: allVolumes)
        let browsableVolumes = allVolumes.filter(\.isBrowsable)
        let localHost = NetworkVolumeMounter.localHostDisplayName()
        var groups: [String: [DirectoryHotlistEntry]] = [:]
        var groupOrder: [String] = []
        for entry in hotlist.entries {
            let entryToolTip = toolTip(for: entry.path, volumes: browsableVolumes, localHost: localHost, hostCache: hostCache)
            guard let name = entry.group?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                menu.addItem(item(for: entry, toolTip: entryToolTip, dispatcher: commandDispatcher))
                continue
            }
            if groups[name] == nil { groupOrder.append(name); groups[name] = [] }
            groups[name, default: []].append(entry)
        }
        for group in groupOrder {
            let groupItem = NSMenuItem(title: group, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: group)
            for entry in groups[group] ?? [] {
                let entryToolTip = toolTip(for: entry.path, volumes: browsableVolumes, localHost: localHost, hostCache: hostCache)
                submenu.addItem(item(for: entry, toolTip: entryToolTip, dispatcher: commandDispatcher))
            }
            groupItem.submenu = submenu
            menu.addItem(groupItem)
        }
        if currentDirectory() != nil {
            menu.addItem(commandItem(id: "navigation.hotlistAddCurrent", payload: nil,
                                     dispatcher: commandDispatcher))
        }
        menu.addItem(commandItem(id: "navigation.hotlistConfigure", payload: nil,
                                 dispatcher: commandDispatcher))
    }

    private func toolTip(
        for path: String,
        volumes: [MountedVolume],
        localHost: String,
        hostCache: NetworkVolumeHostCache
    ) -> String {
        if let url = URL(string: path), let scheme = url.scheme, !scheme.isEmpty, scheme != "file" {
            let host = NetworkVolumeMounter.normalizedHostName(url.host) ?? url.host
            let proto = scheme.uppercased()
            let badge = NetworkVolumeInfo.formatServerBadge(host: host, protocolName: proto)
            return NetworkVolumeInfo.formatLocationToolTip(path: path, serverLabel: badge)
        }
        let fileURL = URL(fileURLWithPath: path)
        let meta = hostCache.resolveLocalMetadata(for: fileURL, volumes: volumes, localHost: localHost)
        return NetworkVolumeInfo.formatLocationToolTip(path: path, serverLabel: meta.badge, serverURL: meta.serverURL)
    }

    private func item(for entry: DirectoryHotlistEntry, toolTip: String, dispatcher: CommandDispatcher) -> NSMenuItem {
        let title = entry.shortcutIndex.map { "\($0).  \(entry.name)" } ?? entry.name
        let item = NSMenuItem(title: title, action: #selector(CommandDispatcher.dispatchMenuItem(_:)), keyEquivalent: "")
        item.target = dispatcher
        item.representedObject = CommandMenuInvocation(commandID: "navigation.hotlistEntry", payload: entry.path)
        item.toolTip = toolTip
        if let index = entry.shortcutIndex, (1...9).contains(index) {
            let binding = KeyBinding(key: .character(String(index)), modifiers: [.control], scope: .application)
            if let shortcut = AppKitKeyBindingAdapter.menuEquivalent(for: binding) {
                item.keyEquivalent = shortcut.key
                item.keyEquivalentModifierMask = shortcut.modifiers
            }
        }
        return item
    }

    private func commandItem(id: String, payload: Any?, dispatcher: CommandDispatcher) -> NSMenuItem {
        let commandID = CommandID(id)
        let title = dispatcher.localizedTitle(for: commandID) ?? id
        let item = NSMenuItem(title: title, action: #selector(CommandDispatcher.dispatchMenuItem(_:)), keyEquivalent: "")
        item.target = dispatcher
        item.representedObject = CommandMenuInvocation(commandID: commandID, payload: payload)
        return item
    }

    func addCurrentDirectory() {
        guard let value = currentDirectory() else { return }
        editor = HotlistEditorWindowController(store: store, initialDirectory: value)
        editor?.onSaved = { [weak self] in self?.reload() }
        editor?.showWindow(nil)
    }

    func configure(centeredOn parentWindow: NSWindow?) {
        if let window = editor?.window, window.isVisible {
            WindowCentering.center(window, on: parentWindow)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let controller = HotlistEditorWindowController(store: store)
        controller.onSaved = { [weak self] in self?.reload() }
        editor = controller
        controller.showWindow(nil)
        WindowCentering.center(controller.window, on: parentWindow)
    }
}

@MainActor
public final class HotlistEditorWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let store: DirectoryHotlistStore
    private let table = NSTableView()
    private var entries: [DirectoryHotlistEntry] = []
    private var loading = false
    private var saveGeneration = 0
    private let persistenceQueue = DispatchQueue(label: "io.wsagency.Wscommander.hotlist-store", qos: .utility)
    var onSaved: (() -> Void)?

    public init(storeURL: URL = HotlistMenuController.defaultStoreURL, initialDirectory: URL? = nil) {
        self.store = DirectoryHotlistStore(url: storeURL)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 690, height: 390), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = String(localized: "Directory Hotlist", comment: "Directory hotlist window title.")
        super.init(window: window)
        buildUI()
        load(initialDirectory: initialDirectory)
    }

    public convenience init(store: DirectoryHotlistStore, initialDirectory: URL? = nil) {
        self.init(storeURL: store.url, initialDirectory: initialDirectory)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func buildUI() {
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.documentView = table
        for (key, title, width) in [
            ("name", String(localized: "Name", comment: "Hotlist name column heading."), 180.0),
            ("path", String(localized: "Path", comment: "Hotlist path column heading."), 270.0),
            ("group", String(localized: "Group", comment: "Hotlist group column heading."), 110.0),
            ("shortcut", String(localized: "Shortcut", comment: "Hotlist shortcut column heading."), 75.0)
        ] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key)); column.title = title; column.width = width; column.isEditable = true; table.addTableColumn(column)
        }
        table.dataSource = self; table.delegate = self; table.allowsMultipleSelection = false; table.registerForDraggedTypes([.string]); table.setAccessibilityLabel(String(localized: "Directory hotlist entries", comment: "Accessibility label for saved directory hotlist entries."))
        let add = button(String(localized: "Add", comment: "Add an entry to the directory hotlist."), #selector(addEntry)); let remove = button(String(localized: "Remove", comment: "Remove the selected hotlist entry."), #selector(removeEntry))
        let rename = button(String(localized: "Rename", comment: "Rename the selected hotlist entry."), #selector(renameEntry)); let done = button(String(localized: "Done", comment: "Close the directory hotlist window."), #selector(closeWindow))
        let bar = NSStackView(views: [add, remove, rename, done]); bar.orientation = .horizontal; bar.distribution = .fill; bar.spacing = 8
        let root = NSStackView(views: [scroll, bar]); root.orientation = .vertical; root.spacing = 10; root.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 250).isActive = true
        window?.contentView = root
        window?.initialFirstResponder = table
        table.nextKeyView = add
        add.nextKeyView = remove
        remove.nextKeyView = rename
        rename.nextKeyView = done
        done.nextKeyView = table
    }

    private func button(_ title: String, _ action: Selector) -> NSButton { let b = NSButton(title: title, target: self, action: action); b.bezelStyle = .rounded; b.setAccessibilityLabel(title); return b }
    private func load(initialDirectory: URL?) {
        loading = true; let store = self.store
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let loaded = (try? store.load())?.entries ?? []
            DispatchQueue.main.async {
                guard let self else { return }
                self.entries = loaded
                var addedCurrentDirectory = false
                if let directory = initialDirectory, !loaded.contains(where: { URL(fileURLWithPath: $0.path).standardizedFileURL == directory.standardizedFileURL }) {
                    self.entries.append(DirectoryHotlistEntry(name: directory.lastPathComponent.isEmpty ? directory.path : directory.lastPathComponent, path: directory.path))
                    addedCurrentDirectory = true
                }
                self.loading = false; self.table.reloadData()
                if initialDirectory != nil, let row = self.entries.indices.last { self.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
                if addedCurrentDirectory { self.persist() }
            }
        }
    }

    public func numberOfRows(in tableView: NSTableView) -> Int { entries.count }
    public func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard entries.indices.contains(row), let key = tableColumn?.identifier.rawValue else { return nil }
        let entry = entries[row]
        switch key { case "name": return entry.name; case "path": return entry.path; case "group": return entry.group ?? ""; case "shortcut": return entry.shortcutIndex.map(String.init) ?? ""; default: return nil }
    }
    public func tableView(_ tableView: NSTableView, setObjectValue value: Any?, for tableColumn: NSTableColumn?, row: Int) {
        guard entries.indices.contains(row), let key = tableColumn?.identifier.rawValue else { return }
        let text = (value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if (key == "name" || key == "path"), text.isEmpty { NSSound.beep(); return }
        if key == "shortcut", !text.isEmpty, Int(text) == nil { NSSound.beep(); return }
        switch key {
        case "name": entries[row].name = text
        case "path": entries[row].path = text
        case "group": entries[row].group = text.isEmpty ? nil : text
        case "shortcut": entries[row].shortcutIndex = Int(text)
        default: return
        }
        persist()
    }
    public func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation { .move }
    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? { NSString(string: entries[row].id.uuidString) }
    public func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let id = info.draggingPasteboard.string(forType: .string).flatMap(UUID.init(uuidString:)), let source = entries.firstIndex(where: { $0.id == id }) else { return false }
        let target = min(max(0, row), entries.count - 1); let entry = entries.remove(at: source); entries.insert(entry, at: target); table.reloadData(); table.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false); persist(); return true
    }
    @objc private func addEntry() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window!) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            let name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
            self.entries.append(DirectoryHotlistEntry(name: name, path: url.path)); self.table.reloadData(); self.persist()
        }
    }
    @objc private func removeEntry() { let row = table.selectedRow; guard entries.indices.contains(row) else { return }; entries.remove(at: row); table.reloadData(); persist() }
    @objc private func renameEntry() {
        let row = table.selectedRow; guard entries.indices.contains(row) else { return }
        let alert = NSAlert(); alert.messageText = String(localized: "Rename Hotlist Entry", comment: "Alert title for renaming a directory hotlist entry."); alert.addButton(withTitle: String(localized: "Rename", comment: "Apply the hotlist entry name change.")); alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel renaming a hotlist entry."))
        let field = NSTextField(string: entries[row].name); field.frame = NSRect(x: 0, y: 0, width: 260, height: 24); field.setAccessibilityLabel(String(localized: "Hotlist entry name", comment: "Accessibility label for the directory hotlist entry rename field.")); alert.accessoryView = field
        alert.beginSheetModal(for: window!) { [weak self] response in guard response == .alertFirstButtonReturn, let self else { return }; self.entries[row].name = field.stringValue; self.table.reloadData(); self.persist() }
    }
    @objc private func closeWindow() { window?.close() }
    private func persist() {
        guard !loading else { return }
        saveGeneration += 1; let generation = saveGeneration; let entries = self.entries; let store = self.store
        persistenceQueue.async { [weak self] in
            do {
                try store.save(DirectoryHotlist(entries: entries))
                DispatchQueue.main.async {
                    guard let self, self.saveGeneration == generation else { return }
                    self.onSaved?()
                }
            }
            catch { DispatchQueue.main.async { guard let self, self.saveGeneration == generation else { return }; NSSound.beep() } }
        }
    }
}
