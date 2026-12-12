import AppKit
import WscommanderCore

extension GitBadge {
    var symbol: String {
        switch self {
        case .modified: "M"
        case .staged: "A"
        case .untracked: "?"
        case .conflict: "U"
        case .ignored: ""
        }
    }

    var label: String {
        switch self {
        case .modified: String(localized: "Git modified")
        case .staged: String(localized: "Git staged")
        case .untracked: String(localized: "Git untracked")
        case .conflict: String(localized: "Git conflict")
        case .ignored: String(localized: "Git ignored")
        }
    }
}

@MainActor
final class PaneGitAdapter: NSObject {
    let button = NSButton()
    var onChange: ((GitSnapshot?) -> Void)?
    var performSwitch: ((GitBranch, GitSnapshot, GitStashConfirmation?) async throws -> Void)?
    private(set) var snapshot: GitSnapshot?
    private var location: PaneLocation?
    private var loading: Task<Void, Never>?
    private var preparation: Task<Void, Never>?
    private var picker: NSPopover?
    private var switching = false

    override init() {
        super.init()
        button.isHidden = true
        button.bezelStyle = .roundRect
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.cell?.lineBreakMode = .byTruncatingMiddle
        button.setContentCompressionResistancePriority(.init(510), for: .horizontal)
        let minimum = button.widthAnchor.constraint(greaterThanOrEqualToConstant: 52)
        minimum.priority = .defaultHigh
        minimum.isActive = true
        button.widthAnchor.constraint(lessThanOrEqualToConstant: 170).isActive = true
        button.target = self
        button.action = #selector(showBranches)
        button.setAccessibilityLabel(String(localized: "Git branches"))
    }

    deinit {
        loading?.cancel()
        preparation?.cancel()
    }

    func refresh(_ newLocation: PaneLocation?) {
        loading?.cancel()
        if newLocation != location {
            location = newLocation
            publish(nil)
        }
        guard case .local(let directory) = newLocation else { return }
        loading = Task(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            let value = try? await GitRepository.shared.inspect(directory)
            guard !Task.isCancelled else { return }
            self?.publish(value)
        }
    }

    private func publish(_ value: GitSnapshot?) {
        guard snapshot != value else { return }
        preparation?.cancel()
        picker?.close()
        snapshot = value
        button.isHidden = value == nil
        if let value {
            let name = value.branch ?? String(localized: "Detached HEAD") + " " + String(value.oid.prefix(8))
            var title = name
            if value.changes > 0 { title += " • \(value.changes)" }
            if let ahead = value.ahead, let behind = value.behind { title += " ↑\(ahead) ↓\(behind)" }
            button.title = title
            button.toolTip = value.root.path + "\n" + title
            button.setAccessibilityValue(title)
        }
        onChange?(value)
    }

    @objc private func showBranches() {
        guard let snapshot, !switching else { return }
        let popover = NSPopover()
        let controller = GitBranchPicker(snapshot: snapshot)
        controller.choose = { [weak self, weak popover] branch in
            popover?.close()
            self?.confirm(branch, in: snapshot)
        }
        popover.behavior = .transient
        popover.contentViewController = controller
        picker = popover
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    }

    private func confirm(_ branch: GitBranch, in expected: GitSnapshot) {
        guard let window = button.window, snapshot == expected, !switching else { return }
        switching = true
        button.isEnabled = false
        preparation = Task { [weak self, weak window] in
            defer {
                self?.preparation = nil
                self?.switching = false
                self?.button.isEnabled = true
            }
            do {
                let stash = expected.changes > 0 ? try await GitRepository.shared.prepareStash(in: expected) : nil
                guard !Task.isCancelled, let self, let window, self.button.window === window,
                      self.snapshot == expected else { return }
                self.preparation = nil
                let alert = NSAlert()
                alert.messageText = String(localized: "Switch Git branch?")
                var details = expected.root.path + "\n" + branch.name
                if branch.remote { details += "\n" + String(localized: "Create a local tracking branch.") }
                if stash != nil {
                    details += "\n\n" + String(localized: "Stash tracked and untracked changes before switching. Ignored files stay in place. Restore the stash manually with Git.")
                }
                alert.informativeText = details
                alert.addButton(withTitle: String(localized: "Cancel"))
                let action = alert.addButton(withTitle: stash != nil ? String(localized: "Stash and Switch") : String(localized: "Switch Branch"))
                if stash != nil { action.setAccessibilityIdentifier("git-stash-and-switch") }
                guard await alert.beginSheetModal(for: window) == .alertSecondButtonReturn,
                      self.snapshot == expected, let performSwitch = self.performSwitch else { return }
                // Navigation may cancel preparation but must never interrupt a checkout or stash.
                try await performSwitch(branch, expected, stash)
            } catch {
                guard !Task.isCancelled, let window, self?.button.window === window else { return }
                let failure = NSAlert()
                failure.messageText = String(localized: "Could not switch Git branches.")
                if case GitError.stashMayExist = error {
                    failure.informativeText = String(localized: "Check the working tree and Git stash before retrying. Your changes may already be stashed.")
                } else {
                    failure.informativeText = String(localized: "Check for changes, conflicts, custom filters or an unavailable branch. Refresh and try again.")
                }
                failure.beginSheetModal(for: window, completionHandler: nil)
            }
        }
    }
}

@MainActor
private final class GitBranchPicker: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    var choose: ((GitBranch) -> Void)?
    private let snapshot: GitSnapshot
    private let search = NSSearchField()
    private let table = NSTableView()
    private let action = NSButton()
    private let status = NSTextField(labelWithString: "")
    private var branches = [GitBranch]()
    private var matches = [GitBranch]()

    init(snapshot: GitSnapshot) {
        self.snapshot = snapshot
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { return nil }

    override func loadView() {
        search.setAccessibilityIdentifier("git-branch-search")
        search.placeholderString = String(localized: "Search Git branches")
        search.setAccessibilityLabel(search.placeholderString)
        search.delegate = self
        search.sendsSearchStringImmediately = true
        let column = NSTableColumn(identifier: .init("branch"))
        column.title = String(localized: "Git branches")
        column.width = 335
        table.setAccessibilityIdentifier("git-branch-table")
        table.addTableColumn(column)
        table.setAccessibilityLabel(column.title)
        table.headerView = nil
        table.delegate = self
        table.dataSource = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        action.setAccessibilityIdentifier("git-branch-switch")
        action.title = String(localized: "Switch Branch")
        action.setAccessibilityLabel(action.title)
        action.bezelStyle = .rounded
        action.isEnabled = false
        action.target = self
        action.action = #selector(selectBranch)
        status.stringValue = String(localized: "Loading…")
        status.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: [search, scroll, status, action])
        stack.orientation = .vertical
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: 350),
            scroll.heightAnchor.constraint(equalToConstant: 220),
            search.widthAnchor.constraint(equalTo: scroll.widthAnchor),
            status.widthAnchor.constraint(equalTo: scroll.widthAnchor)
        ])
        view = stack
        preferredContentSize = stack.fittingSize
        search.nextKeyView = table
        table.nextKeyView = action
        action.nextKeyView = search
        Task { [weak self, snapshot] in
            let values = try? await GitRepository.shared.branches(in: snapshot)
            guard let self else { return }
            guard let values else {
                self.status.stringValue = String(localized: "Could not load Git branches.")
                return
            }
            self.branches = values
            self.filter()
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(search)
    }

    func controlTextDidChange(_ obj: Notification) { filter() }

    private func filter() {
        matches = branches.filter { search.stringValue.isEmpty || $0.name.localizedCaseInsensitiveContains(search.stringValue) }
        table.deselectAll(nil)
        table.reloadData()
        action.isEnabled = false
        status.stringValue = snapshot.canSwitch
            ? (matches.isEmpty ? String(localized: "No matching branches") : snapshot.root.path)
            : String(localized: "Switching is unavailable in this working tree.")
        status.toolTip = status.stringValue
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let branch = matches[row]
        let current = !branch.remote && branch.name == snapshot.branch
        let scope = branch.remote ? String(localized: "Remote") : String(localized: "Local")
        let label = NSTextField(labelWithString: (current ? "✓ " : "") + scope + "  " + branch.name)
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = branch.name
        label.setAccessibilityLabel(label.stringValue)
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard matches.indices.contains(table.selectedRow) else { action.isEnabled = false; return }
        let branch = matches[table.selectedRow]
        action.isEnabled = snapshot.canSwitch && !branch.checkedOut && (branch.remote || branch.name != snapshot.branch)
    }

    @objc private func selectBranch() {
        guard action.isEnabled, matches.indices.contains(table.selectedRow) else { return }
        choose?(matches[table.selectedRow])
    }
}
