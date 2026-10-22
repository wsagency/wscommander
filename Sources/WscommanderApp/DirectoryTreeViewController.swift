import AppKit
import WscommanderCore

@MainActor
public final class DirectoryTreeViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate {
    private let rootURL: URL
    private var tree: DirectoryTree
    private let outline = NSOutlineView()
    private let scroll = NSScrollView()
    private let filterField = NSSearchField()
    private let showHiddenButton = NSButton(checkboxWithTitle: String(localized: "Show hidden folders", comment: "Toggle visibility of hidden folders in the directory tree."), target: nil, action: nil)
    private let worker = DispatchQueue(label: "io.wsagency.Wscommander.directory-tree", qos: .userInitiated)
    private let backgroundState: DirectoryTreeWorkerState
    private var generation = 0
    private var filterText = ""
    private var revealedLocation: URL?
    private var activeChooser: DirectoryTreeChooserWindowController?
    public var onSelectDirectory: ((URL) -> Void)?

    public init(root: URL, showsHiddenDirectories: Bool = false) throws {
        rootURL = root.standardizedFileURL
        tree = try DirectoryTree(root: rootURL, showsHiddenDirectories: showsHiddenDirectories)
        backgroundState = DirectoryTreeWorkerState(tree)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    public override func loadView() {
        let root = NSVisualEffectView()
        root.material = .sidebar
        root.blendingMode = .behindWindow
        root.state = .followsWindowActiveState
        filterField.placeholderString = String(localized: "Filter folders", comment: "Directory tree filter placeholder.")
        filterField.delegate = self
        filterField.setAccessibilityLabel(String(localized: "Filter directories", comment: "Accessibility label for the directory tree filter."))
        filterField.setAccessibilityIdentifier("directory-tree-filter")
        filterField.nextKeyView = showHiddenButton
        showHiddenButton.nextKeyView = outline
        outline.nextKeyView = filterField
        showHiddenButton.state = tree.showsHiddenDirectories ? .on : .off
        showHiddenButton.target = self
        showHiddenButton.action = #selector(toggleHidden)
        showHiddenButton.setAccessibilityLabel(String(localized: "Show hidden folders", comment: "Accessibility label for showing hidden folders."))
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("directory"))
        column.title = String(localized: "Directories", comment: "Directory tree table column title.")
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.dataSource = self
        outline.delegate = self
        outline.headerView = NSTableHeaderView()
        outline.rowHeight = 22
        outline.setAccessibilityLabel(String(localized: "Directory tree", comment: "Accessibility label for the directory tree."))
        outline.setAccessibilityIdentifier("directory-tree-outline")
        outline.doubleAction = #selector(activateSelection)
        outline.target = self
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        outline.backgroundColor = .clear
        let controls = NSStackView(views: [filterField, showHiddenButton])
        controls.orientation = .vertical
        controls.alignment = .width
        controls.spacing = 8
        let stack = NSStackView(views: [controls, scroll])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            filterField.widthAnchor.constraint(greaterThanOrEqualToConstant: 120)
        ])
        view = root
        outline.reloadData()
        outline.expandItem(rootURL.path)
    }

    public func reveal(_ url: URL) {
        let target = url.standardizedFileURL
        revealedLocation = target
        generation += 1; let request = generation
        let state = backgroundState
        worker.async { [weak self] in
            var copy = state.tree
            let result = try? copy.reveal(target)
            guard result == true else { return }
            state.tree = copy
            DispatchQueue.main.async {
                guard let self, request == self.generation else { return }
                self.tree = copy
                self.outline.reloadData()
                let rootPath = self.rootURL.path
                let prefix = rootPath == "/" ? "/" : rootPath + "/"
                guard target.path == rootPath || target.path.hasPrefix(prefix) else { return }
                var ancestorPaths: [String] = []
                var current = target.deletingLastPathComponent()
                while current.path != rootPath && current.path.hasPrefix(prefix) {
                    ancestorPaths.append(current.path)
                    current.deleteLastPathComponent()
                }
                ancestorPaths.append(rootPath)
                for path in ancestorPaths.reversed() where copy.node(at: URL(fileURLWithPath: path))?.isExpanded == true {
                    self.outline.expandItem(path)
                }
                let row = self.outline.row(forItem: target.path)
                guard row >= 0 else { return }
                self.outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                self.outline.scrollRowToVisible(row)
            }
        }
    }

    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = node(for: item) else { return 1 }
        guard node.isExpanded, let children = node.children else { return 0 }
        return filtered(children).count
    }
    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = node(for: item) else { return tree.root.url.path }
        return filtered(node.children ?? [])[index].url.path
    }
    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = node(for: item) else { return tree.root.canExpand }
        return node.canExpand && (node.children == nil || !node.children!.isEmpty || node.isUnreadable)
    }
    public func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = node(for: item) else { return nil }
        let cell = NSTableCellView()
        let image = NSImageView(); image.image = NSImage(systemSymbolName: node.isSymlink ? "folder.badge.arrowtriangle.2.circlepath" : (node.isUnreadable ? "folder.badge.questionmark" : "folder"), accessibilityDescription: String(localized: "Folder", comment: "Accessibility description for a folder icon."))
        let text = NSTextField(labelWithString: node.name + (node.isUnreadable ? " (\(String(localized: "Unreadable", comment: "Status for an inaccessible directory.")))" : "")); text.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: [image, text]); stack.orientation = .horizontal; stack.spacing = 5; stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack); NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4), stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor), stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        cell.textField = text; cell.imageView = image; cell.setAccessibilityLabel(node.name + (node.isUnreadable ? ", \(String(localized: "unreadable", comment: "Accessibility status for an inaccessible directory."))" : "")); return cell
    }
    public func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        guard let node = node(for: item), node.canExpand else { return false }
        guard !node.isExpanded else { return true }
        let url = node.url
        generation += 1; let request = generation
        let state = backgroundState
        worker.async { [weak self] in
            var copy = state.tree
            _ = try? copy.expand(at: url)
            state.tree = copy
            DispatchQueue.main.async { guard let self, request == self.generation else { return }; self.tree = copy; self.outline.reloadItem(url.path, reloadChildren: false); self.outline.expandItem(url.path) }
        }
        return false
    }
    public func outlineViewSelectionDidChange(_ notification: Notification) {
        let row = outline.selectedRow; guard row >= 0, let path = outline.item(atRow: row) as? String, let node = node(for: path), !node.isSymlink else { return }
        onSelectDirectory?(node.url)
    }
    public func controlTextDidChange(_ obj: Notification) { filterText = filterField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).localizedLowercase; outline.reloadData() }
    @objc private func toggleHidden() {
        let show = showHiddenButton.state == .on
        let rootURL = self.rootURL
        let state = backgroundState
        generation += 1; let request = generation
        worker.async { [weak self] in
            guard self != nil, let value = try? DirectoryTree(root: rootURL, showsHiddenDirectories: show) else { return }
            state.tree = value
            DispatchQueue.main.async {
                guard let self, request == self.generation else { return }
                self.tree = value; self.outline.reloadData()
                if let location = self.revealedLocation { self.reveal(location) }
                else { self.outline.expandItem(rootURL.path) }
            }
        }
    }
    @objc private func activateSelection() {
        let row = outline.selectedRow; guard row >= 0, let path = outline.item(atRow: row) as? String, let node = node(for: path), !node.isSymlink else { return }; onSelectDirectory?(node.url)
    }
    private func node(for item: Any?) -> DirectoryTreeNode? { guard let item, let path = item as? String else { return nil }; return tree.node(at: URL(fileURLWithPath: path)) }
    private func filtered(_ nodes: [DirectoryTreeNode]) -> [DirectoryTreeNode] {
        guard !filterText.isEmpty else { return nodes }
        return nodes.filter(matchesFilter)
    }
    private func matchesFilter(_ node: DirectoryTreeNode) -> Bool {
        node.name.localizedLowercase.contains(filterText) || (node.children?.contains(where: matchesFilter) ?? false)
    }
    func presentDirectoryChooser(from parent: NSWindow, commandDispatcher: CommandDispatcher,
                                 revealing url: URL? = nil, completion: @escaping (URL?) -> Void) {
        let chooser = DirectoryTreeChooserWindowController(root: rootURL,
                                                           showsHiddenDirectories: tree.showsHiddenDirectories,
                                                           commandDispatcher: commandDispatcher) { [weak self] value in
            self?.activeChooser = nil
            completion(value)
        }
        activeChooser = chooser
        parent.beginSheet(chooser.window!) { _ in }
        if let url { chooser.reveal(url) }
    }
}

@MainActor
protocol DirectoryChooserCommandTarget: AnyObject {
    func chooseDirectory()
    func cancelDirectoryChoice()
}

@MainActor
private final class DirectoryTreeChooserWindowController: NSWindowController, DirectoryChooserCommandTarget {
    private let completion: (URL?) -> Void
    private let commandDispatcher: CommandDispatcher
    private var selected: URL?
    private var treeController: DirectoryTreeViewController?
    init(root: URL, showsHiddenDirectories: Bool, commandDispatcher: CommandDispatcher,
         completion: @escaping (URL?) -> Void) {
        self.completion = completion
        self.commandDispatcher = commandDispatcher
        let window = DirectoryTreeChooserWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 520),
                                                styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = String(localized: "Choose Directory from Tree", comment: "Directory tree chooser window title.")
        super.init(window: window)
        window.onKeyDown = { [weak self] event in
            guard let self else { return false }
            return self.commandDispatcher.route(event, scope: .directoryChooser, sender: self)
        }
        do {
            let tree = try DirectoryTreeViewController(root: root, showsHiddenDirectories: showsHiddenDirectories)
            treeController = tree
            tree.onSelectDirectory = { [weak self] in self?.selected = $0 }
            let ok = NSButton(title: String(localized: "Choose", comment: "Confirm the directory tree selection."), target: self, action: #selector(dispatchChoose))
            let cancel = NSButton(title: String(localized: "Cancel", comment: "Cancel the directory tree chooser."), target: self, action: #selector(dispatchCancel))
            window.initialFirstResponder = tree.view.subviews.first(where: { $0.identifier?.rawValue == "directory-tree-filter" }) ?? tree.view
            window.defaultButtonCell = ok.cell as? NSButtonCell
            cancel.keyEquivalent = "\u{1b}"
            tree.view.nextKeyView = cancel
            cancel.nextKeyView = ok
            ok.nextKeyView = tree.view

            let buttons = NSStackView(views: [NSView(), cancel, ok]); buttons.orientation = .horizontal; buttons.spacing = 8
            let stack = NSStackView(views: [tree.view, buttons]); stack.orientation = .vertical; stack.spacing = 8; stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10); window.contentView = stack
        } catch { window.contentView = NSTextField(labelWithString: error.localizedDescription) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    @objc private func dispatchChoose() { _ = commandDispatcher.invoke("directoryChooser.choose", sender: self) }
    @objc private func dispatchCancel() { _ = commandDispatcher.invoke("directoryChooser.cancel", sender: self) }
    func chooseDirectory() { finish(selected) }
    func cancelDirectoryChoice() { finish(nil) }
    private func finish(_ value: URL?) { guard let window else { return }; if let parent = window.sheetParent { parent.endSheet(window) }; window.close(); completion(value) }
    func reveal(_ url: URL) { treeController?.reveal(url) }
}
@MainActor
private final class DirectoryTreeChooserWindow: NSWindow {
    var onKeyDown: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown?(event) == true { return }
        super.sendEvent(event)
    }
}
private final class DirectoryTreeWorkerState: @unchecked Sendable {
    var tree: DirectoryTree
    init(_ tree: DirectoryTree) { self.tree = tree }
}
