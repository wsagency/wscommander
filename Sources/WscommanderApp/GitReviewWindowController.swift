import AppKit
import WscommanderCore

private final class GitReviewWindow: NSWindow {
    var route: ((NSEvent) -> Bool)?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, route?(event) == true { return }
        super.sendEvent(event)
    }
}

private func watchWorkingDirectory(_ url: URL) async throws -> DirectoryWatchSession {
    try Task.checkCancellation()
    return try FSEventsDirectoryWatcher().watch(url.deletingLastPathComponent())
}

private enum ReviewMode: Int { case unified, paired, blame, tree }

private struct ReviewRow: Sendable {
    let cells: [String]
    var treeFile: GitReviewFile?
}

// Prepare strings off the main actor. Only the visible rows get AppKit views.
private func reviewRows(_ file: GitReviewFile?, mode: ReviewMode, snapshot: GitSnapshot) async throws -> [ReviewRow] {
    let repo = GitRepository.shared
    var rows = [ReviewRow]()
    if mode == .tree {
        var parent = [String]()
        for item in try await repo.repositoryFiles(in: snapshot) {
            try Task.checkCancellation()
            let components = item.path.utf8.split(separator: 47).map { String(decoding: $0, as: UTF8.self) }
            let common = zip(parent, components.dropLast()).prefix { $0 == $1 }.count
            parent = Array(components.dropLast())
            for depth in common..<components.count {
                guard rows.count < 150_000, depth < 128 else { throw GitError.unavailable }
                let folder = depth < parent.count
                rows.append(.init(cells: [String(repeating: "  ", count: depth) + components[depth] + (folder ? "/" : "")],
                                  treeFile: folder ? nil : item))
            }
        }
        return rows
    }
    guard let file else { return [] }
    if mode == .blame {
        for (index, line) in try await repo.blame(file, in: snapshot).enumerated() {
            try Task.checkCancellation()
            rows.append(.init(cells: ["\(line.oid.prefix(9))  \(line.author)", "\(index + 1)  \(line.text)"]))
        }
    } else if file.scope == .conflict {
        for row in try await repo.reviewConflict(file, in: snapshot) {
            try Task.checkCancellation()
            rows.append(.init(cells: [row.base ?? "", row.ours ?? "", row.theirs ?? ""]))
        }
    } else {
        let diff = try await repo.reviewDiff(file, in: snapshot)
        var added = [ReviewRow]()
        for line in diff {
            try Task.checkCancellation()
            if mode == .paired {
                let left = line.left.map { (line.kind == .equal ? "  " : "− ") + $0 } ?? ""
                let right = line.right.map { (line.kind == .equal ? "  " : "+ ") + $0 } ?? ""
                rows.append(.init(cells: [left, right]))
            } else if line.kind == .equal {
                rows += added
                added.removeAll(keepingCapacity: true)
                rows.append(.init(cells: ["  " + (line.left ?? "")]))
            } else {
                if let left = line.left { rows.append(.init(cells: ["− " + left])) }
                if let right = line.right { added.append(.init(cells: ["+ " + right])) }
            }
        }
        rows += added
    }
    return rows
}

@MainActor
final class GitReviewWindowController: NSWindowController, NSWindowDelegate, NSTableViewDelegate, NSTableViewDataSource {
    var openFile: ((URL, Bool) -> Void)?
    var onClose: (() -> Void)?
    private let source = NSPopUpButton()
    private let revision = NSPopUpButton()
    private let mode = NSPopUpButton()
    private let filesTable = NSTableView()
    private let detail = NSTableView()
    private let status = NSTextField(labelWithString: "")
    private let inspect = NSButton()
    private let edit = NSButton()
    private var snapshot: GitSnapshot?
    private var revisions = [GitRevision]()
    private var files = [GitReviewFile]()
    private var rows = [ReviewRow]()
    private var listTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?
    private var openTask: Task<Void, Never>?
    private var watchTask: Task<Void, Never>?
    private var debounce: Task<Void, Never>?
    private var reloading = false
    private var pendingTreePath: String?
    private var selection: GitReviewFile? {
        files.indices.contains(filesTable.selectedRow) ? files[filesTable.selectedRow] : nil
    }
    private var showingTree: Bool { mode.indexOfSelectedItem == ReviewMode.tree.rawValue }
    private var treeSelection: GitReviewFile? {
        rows.indices.contains(detail.selectedRow) ? rows[detail.selectedRow].treeFile : nil
    }
    private var workingSelection: GitReviewFile? {
        guard listTask == nil, source.indexOfSelectedItem < 2,
              let file = showingTree ? treeSelection : selection,
              file.scope != .revision, file.status != "D" else { return nil }
        return file
    }
    private(set) var canOpen = false {
        didSet {
            inspect.isEnabled = canOpen
            edit.isEnabled = canOpen
        }
    }

    init(dispatcher: CommandDispatcher) {
        let window = GitReviewWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 650),
                                     styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                     backing: .buffered, defer: false)
        super.init(window: window)
        window.title = String(localized: "Git Review")
        window.minSize = NSSize(width: 880, height: 420)
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.route = { [weak self, weak dispatcher] event in
            guard let self, let dispatcher,
                  let binding = AppKitKeyBindingAdapter.binding(for: event, scope: .pane) else { return false }
            for id: CommandID in ["file.inspect", "file.edit"] {
                let bindings = dispatcher.effectiveBindings(for: id)
                if bindings.contains(binding) || bindings.contains(KeyBinding(key: binding.key,
                    modifiers: binding.modifiers.subtracting(.function), scope: .pane)) {
                    self.openWorkingFile(edit: id == "file.edit")
                    return true
                }
            }
            return false
        }
        source.addItems(withTitles: [String(localized: "Changed Files"), String(localized: "Repository Files"),
                                     String(localized: "Commits"), String(localized: "Stashes")])
        mode.addItems(withTitles: [String(localized: "Unified Diff"), String(localized: "Side by Side"),
                                   String(localized: "Blame"), String(localized: "Codebase Tree")])
        source.target = self
        source.action = #selector(changeSource)
        revision.target = self
        revision.action = #selector(changeRevision)
        revision.isHidden = true
        revision.lineBreakMode = .byTruncatingTail
        revision.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        mode.target = self
        mode.action = #selector(preview)
        let refresh = NSButton(title: String(localized: "Refresh"), target: self, action: #selector(refreshList))
        inspect.title = String(localized: "F3 View")
        edit.title = String(localized: "F4 Edit")
        for button in [inspect, edit] {
            button.target = self
            button.action = #selector(openButton(_:))
            button.isEnabled = false
        }
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let controls: [(NSControl, String, String)] = [
            (source, "source", String(localized: "Git file list")), (revision, "revision", String(localized: "Revision")),
            (filesTable, "files", String(localized: "Repository Files")), (mode, "mode", String(localized: "Review mode")),
            (detail, "detail", String(localized: "Git Review")), (inspect, "inspect", inspect.title),
            (edit, "edit", edit.title), (refresh, "refresh", refresh.title)
        ]
        for (index, (view, identifier, label)) in controls.enumerated() {
            view.setAccessibilityIdentifier("git-review-" + identifier)
            view.setAccessibilityLabel(label)
            view.nextKeyView = controls[(index + 1) % controls.count].0
        }
        status.setAccessibilityLabel(String(localized: "Git Review"))
        window.initialFirstResponder = filesTable
        window.autorecalculatesKeyViewLoop = false
        func scroll(_ table: NSTableView) -> NSScrollView {
            table.delegate = self
            table.dataSource = self
            table.rowHeight = 21
            table.usesAlternatingRowBackgroundColors = true
            table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            let scroll = NSScrollView()
            scroll.hasHorizontalScroller = true
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.documentView = table
            scroll.borderType = .bezelBorder
            return scroll
        }
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        let left = scroll(filesTable), right = scroll(detail)
        split.addArrangedSubview(left)
        split.addArrangedSubview(right)
        columns(filesTable, [String(localized: "Git status"), String(localized: "Path")])
        columns(detail, [String(localized: "Unified Diff")])
        detail.target = self
        detail.doubleAction = #selector(selectTreeFile)
        let top = NSStackView(views: [source, revision, NSView(), mode, refresh])
        let bottom = NSStackView(views: [status, NSView(), inspect, edit])
        let content = window.contentView!
        for view in [top, split, bottom] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
            view.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12).isActive = true
            view.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12).isActive = true
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            split.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 8),
            bottom.topAnchor.constraint(equalTo: split.bottomAnchor, constant: 8),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            left.widthAnchor.constraint(greaterThanOrEqualToConstant: 255),
            right.widthAnchor.constraint(greaterThanOrEqualToConstant: 360),
            revision.widthAnchor.constraint(lessThanOrEqualToConstant: 350)
        ])
        content.layoutSubtreeIfNeeded()
        split.setPosition(330, ofDividerAt: 0)
    }

    required init?(coder: NSCoder) { return nil }

    func load(_ snapshot: GitSnapshot) {
        self.snapshot = snapshot
        refreshList()
    }

    func windowWillClose(_ notification: Notification) {
        listTask?.cancel()
        stopPreview()
        snapshot = nil
        onClose?()
    }

    @objc private func changeSource() {
        revision.removeAllItems()
        revisions = []
        refreshList()
    }

    @objc private func changeRevision() { refreshList() }

    @objc private func refreshList() {
        guard let snapshot else { return }
        listTask?.cancel()
        stopPreview()
        let index = source.indexOfSelectedItem
        let selected = selection
        let target = pendingTreePath
        pendingTreePath = nil
        let preferred = revisions.indices.contains(revision.indexOfSelectedItem) ? revisions[revision.indexOfSelectedItem] : nil
        revision.isHidden = index < 2
        revision.isEnabled = false
        filesTable.isEnabled = false
        status.stringValue = String(localized: "Loading…")
        listTask = Task { [weak self] in
            let repo = GitRepository.shared
            do {
                guard let current = try await repo.inspect(snapshot.root), current.root == snapshot.root else {
                    throw GitError.unavailable
                }
                let history = index >= 2 ? try await repo.revisions(in: current, stashes: index == 3) : []
                let position = history.firstIndex(where: { $0.oid == preferred?.oid }) ?? 0
                let list: [GitReviewFile]
                switch index {
                case 0: list = try await repo.reviewChanges(in: current)
                case 1: list = try await repo.repositoryFiles(in: current)
                default: list = history.isEmpty ? [] : try await repo.revisionFiles(history[position], in: current)
                }
                guard let self, !Task.isCancelled else { return }
                self.snapshot = current
                self.window?.title = String(localized: "Git Review") + " — " + current.root.lastPathComponent
                    + " · " + (current.branch ?? String(current.oid.prefix(10)))
                self.revisions = history
                self.revision.removeAllItems()
                self.revision.addItems(withTitles: history.enumerated().map { offset, item in
                    (index == 3 ? "stash@{\(offset)} " : "") + item.oid.prefix(10) + "  " + item.subject
                })
                if !history.isEmpty { self.revision.selectItem(at: position) }
                self.revision.isEnabled = !history.isEmpty
                self.listTask = nil
                self.filesTable.isEnabled = true
                self.reloading = true
                self.files = list
                self.filesTable.reloadData()
                if !list.isEmpty {
                    let row = list.firstIndex { file in
                        if let target { return file.path == target }
                        return file.path == selected?.path && file.scope == selected?.scope
                    } ?? 0
                    self.filesTable.selectRowIndexes([row], byExtendingSelection: false)
                    self.filesTable.scrollRowToVisible(row)
                }
                self.reloading = false
                self.preview()
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.files = []
                self.filesTable.reloadData()
                self.listTask = nil
                self.status.stringValue = String(localized: "Git review unavailable. Refresh and try again.")
            }
        }
    }

    private func stopPreview() {
        detailTask?.cancel()
        rows = []
        detail.deselectAll(nil)
        cancelWorkingSelection()
        detail.reloadData()
    }

    @objc private func preview() {
        guard let snapshot, listTask == nil, !reloading, let mode = ReviewMode(rawValue: mode.indexOfSelectedItem) else { return }
        stopPreview()
        let file = selection
        let titles: [String]
        if mode == .tree { titles = [String(localized: "Codebase Tree")] }
        else if mode == .blame { titles = [String(localized: "Commit and author"), String(localized: "Line")] }
        else if file?.scope == .conflict {
            titles = [String(localized: "Base"), String(localized: "Ours"), String(localized: "Theirs")]
        } else if mode == .paired {
            switch file?.scope {
            case .staged: titles = ["HEAD", String(localized: "Index")]
            case .revision: titles = [String(localized: "Parent"), String(localized: "Revision")]
            default: titles = [String(localized: "Index"), String(localized: "Working tree")]
            }
        } else { titles = [String(localized: "Unified Diff")] }
        columns(detail, titles)
        guard file != nil || mode == .tree else {
            status.stringValue = String(localized: "No files to review.")
            return
        }
        status.stringValue = String(localized: "Loading…")
        if mode != .tree { updateWorkingSelection() }
        detailTask = Task { [weak self] in
            do {
                let result = try await reviewRows(file, mode: mode, snapshot: snapshot)
                guard let self, !Task.isCancelled else { return }
                self.rows = result
                self.detail.reloadData()
                if mode == .tree {
                    self.status.stringValue = snapshot.root.path
                    if let file, let position = result.firstIndex(where: { $0.treeFile?.path == file.path }) {
                        self.detail.selectRowIndexes([position], byExtendingSelection: false)
                        self.detail.scrollRowToVisible(position)
                    }
                } else {
                    if !result.isEmpty { self.detail.scrollRowToVisible(0) }
                    self.status.stringValue = result.isEmpty ? String(localized: "No text lines to display.") : file?.path ?? snapshot.root.path
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                switch error {
                case FileComparisonError.invalidText: self.status.stringValue = String(localized: "Binary or non-UTF-8 file.")
                case FileComparisonError.textTooLarge: self.status.stringValue = String(localized: "Text comparison exceeds configured size or edit-distance limits.")
                default: self.status.stringValue = String(localized: "Git review unavailable. Refresh and try again.")
                }
            }
        }
    }

    private func cancelWorkingSelection() {
        openTask?.cancel()
        watchTask?.cancel()
        debounce?.cancel()
        canOpen = false
    }

    private func updateWorkingSelection() {
        cancelWorkingSelection()
        guard let snapshot else { return }
        if showingTree { status.stringValue = treeSelection?.path ?? snapshot.root.path }
        guard let file = workingSelection else { return }
        watchTask = Task { [weak self] in
            guard let url = try? await GitRepository.shared.workingURL(file, in: snapshot),
                  !Task.isCancelled, self?.workingSelection == file else { return }
            self?.canOpen = true
            // The tree reflects the index. Only working previews need a live diff refresh.
            guard self?.showingTree == false, let session = try? await watchWorkingDirectory(url) else { return }
            defer { session.stop() }
            for await _ in session.events {
                guard !Task.isCancelled else { return }
                self?.debounce?.cancel()
                self?.debounce = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                    self?.refreshList()
                }
            }
        }
    }

    @objc private func openButton(_ sender: NSButton) { openWorkingFile(edit: sender === edit) }

    func openWorkingFile(edit: Bool) {
        // Revalidate even after enabling the buttons. A key can arrive before
        // validation finishes, or the file may have changed since that check.
        guard let file = workingSelection, let snapshot else { return }
        openTask?.cancel()
        openTask = Task { [weak self] in
            do {
                let url = try await GitRepository.shared.workingURL(file, in: snapshot)
                guard !Task.isCancelled, self?.workingSelection == file else { return }
                self?.openFile?(url, edit)
            } catch {
                guard !Task.isCancelled else { return }
                self?.canOpen = false
                self?.status.stringValue = String(localized: "No regular working file at this path.")
            }
        }
    }

    @objc private func selectTreeFile() {
        guard mode.indexOfSelectedItem == ReviewMode.tree.rawValue, rows.indices.contains(detail.clickedRow),
              let path = rows[detail.clickedRow].treeFile?.path else { return }
        mode.selectItem(at: 0)
        if let row = files.firstIndex(where: { $0.path == path }) {
            let same = filesTable.selectedRow == row
            filesTable.selectRowIndexes([row], byExtendingSelection: false)
            filesTable.scrollRowToVisible(row)
            if same { preview() }
        } else {
            source.selectItem(at: 1)
            pendingTreePath = path
            changeSource()
        }
    }

    private func columns(_ table: NSTableView, _ titles: [String]) {
        for column in table.tableColumns { table.removeTableColumn(column) }
        for (number, title) in titles.enumerated() {
            let column = NSTableColumn(identifier: .init(String(number)))
            column.title = title
            column.minWidth = 90
            column.width = max(100, table.bounds.width / CGFloat(titles.count) - 5)
            if table === filesTable, number == 0 { column.width = 120; column.maxWidth = 150 }
            table.addTableColumn(column)
        }
        table.sizeLastColumnToFit()
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if notification.object as? NSTableView === filesTable {
            preview()
        } else if showingTree, !rows.isEmpty {
            updateWorkingSelection()
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === filesTable ? files.count : rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn.flatMap({ Int($0.identifier.rawValue) }) else { return nil }
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingMiddle
        if tableView === filesTable {
            let file = files[row]
            let scope: String
            switch file.scope {
            case .staged: scope = String(localized: "Staged")
            case .unstaged: scope = String(localized: "Unstaged")
            case .untracked: scope = String(localized: "Untracked")
            case .conflict: scope = String(localized: "Git conflict")
            case .repository, .revision: scope = ""
            }
            let state = scope.isEmpty ? file.status : file.status + "  " + scope
            label.stringValue = column == 0 ? state : file.path
        } else {
            let value = rows[row].cells[column]
            label.stringValue = value
            label.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            if mode.indexOfSelectedItem < 2, selection?.scope != .conflict {
                if value.hasPrefix("+ ") { label.textColor = .systemGreen }
                if value.hasPrefix("− ") { label.textColor = .systemRed }
            }
        }
        label.toolTip = label.stringValue
        label.setAccessibilityLabel(label.stringValue)
        return label
    }
}
