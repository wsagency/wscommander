import AppKit
import WscommanderCore

@MainActor
final class RemoteSyncWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate,
                                        NSTableViewDelegate, NSTableViewDataSource {
    typealias Submit = (PaneOperation, @escaping (PaneOperationReport) -> Void) -> Void
    private static var retained: [RemoteSyncWindowController] = []
    private let store: SyncProfileStore
    private let router: () -> PaneLocationRouter
    private let submit: Submit
    private var profile: RemoteSyncProfile
    private var preview: RemoteSyncPreview?
    private var work: Task<Void, Never>?
    private var running = false
    private var controls: [NSControl] = []
    private var checked = Set<String>()
    private let name = NSTextField()
    private let direction = NSPopUpButton()
    private let include = NSTextField()
    private let exclude = NSTextField()
    private let maximum = NSTextField()
    private let recursive = NSButton(checkboxWithTitle: String(localized: "Include subfolders"), target: nil, action: nil)
    private let endpoints = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private let status = NSTextField(labelWithString: "")
    private let apply = NSButton()
    private let cancel = NSButton()

    static func open(profile: RemoteSyncProfile, store: SyncProfileStore,
                     router: @escaping () -> PaneLocationRouter, submit: @escaping Submit) {
        let controller = RemoteSyncWindowController(profile: profile, store: store, router: router, submit: submit)
        retained.append(controller)
        controller.showWindow(nil)
    }

    init(profile: RemoteSyncProfile, store: SyncProfileStore,
         router: @escaping () -> PaneLocationRouter, submit: @escaping Submit) {
        self.profile = profile
        self.store = store
        self.router = router
        self.submit = submit
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 990, height: 610),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = String(localized: "Synchronize Directories") + " · " + String(localized: "Remote")
        window.minSize = NSSize(width: 940, height: 480)
        window.delegate = self
        configure(window)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        work?.cancel()
        Self.retained.removeAll { $0 === self }
    }

    private func configure(_ window: NSWindow) {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        window.contentView = stack
        func row(_ views: NSView...) { stack.addArrangedSubview(NSStackView(views: views)) }
        func field(_ field: NSTextField, _ title: String, _ text: String, _ width: CGFloat) -> NSStackView {
            field.setAccessibilityLabel(title)
            field.stringValue = text
            field.delegate = self
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
            controls.append(field)
            return NSStackView(views: [NSTextField(labelWithString: title), field])
        }
        func button(_ button: NSButton, _ title: String, _ action: Selector) {
            button.title = title
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
            button.setAccessibilityLabel(title)
            controls.append(button)
        }
        direction.addItems(withTitles: [String(localized: "Download to Mac"), String(localized: "Upload to server")])
        direction.selectItem(at: profile.direction == .download ? 0 : 1)
        direction.setAccessibilityLabel(String(localized: "Transfer direction"))
        direction.setAccessibilityIdentifier("remote-sync-direction")
        direction.target = self
        direction.action = #selector(changed)
        controls.append(direction)
        let save = NSButton()
        button(save, String(localized: "Save profile"), #selector(saveProfile))
        name.setAccessibilityIdentifier("remote-sync-name")
        row(field(name, String(localized: "Profile name"), profile.name, 240), save, direction)
        endpoints.lineBreakMode = .byTruncatingMiddle
        endpoints.isSelectable = true
        stack.addArrangedSubview(endpoints)
        recursive.state = profile.recursive ? .on : .off
        recursive.target = self
        recursive.action = #selector(changed)
        controls.append(recursive)
        row(field(include, String(localized: "Include"), profile.include, 145),
            field(exclude, String(localized: "Exclude"), profile.exclude, 180),
            field(maximum, String(localized: "Max bytes"), profile.maximumBytes.map(String.init) ?? "", 92), recursive)
        for (id, title, size) in [("run", String(localized: "Run"), 60), ("action", String(localized: "Action"), 235),
                                  ("path", String(localized: "Relative Path"), 205), ("local", String(localized: "Mac"), 90),
                                  ("remote", String(localized: "Remote"), 90), ("backup", String(localized: "Previous file"), 245)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = CGFloat(size)
            table.addTableColumn(column)
        }
        table.delegate = self
        table.dataSource = self
        table.rowHeight = 24
        table.setAccessibilityLabel(String(localized: "Directory synchronization preview"))
        table.setAccessibilityIdentifier("remote-sync-table")
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.documentView = table
        stack.addArrangedSubview(scroll)
        stack.addArrangedSubview(status)
        status.lineBreakMode = .byTruncatingMiddle
        status.isSelectable = true
        status.setAccessibilityLabel(String(localized: "Synchronization summary"))
        status.setAccessibilityIdentifier("remote-sync-status")
        for view in [endpoints, scroll, status] { view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -36).isActive = true }
        let compare = NSButton()
        button(compare, String(localized: "Preview"), #selector(scan))
        compare.setAccessibilityIdentifier("remote-sync-preview")
        button(apply, String(localized: "Copy selected"), #selector(copySelection))
        apply.setAccessibilityIdentifier("remote-sync-apply")
        button(cancel, String(localized: "Cancel"), #selector(stop))
        cancel.keyEquivalent = "\u{1b}"
        row(compare, apply, cancel)
        window.initialFirstResponder = name
        window.defaultButtonCell = compare.cell as? NSButtonCell
        window.recalculateKeyViewLoop()
        changed()
    }

    private func settings() throws -> RemoteSyncProfile {
        var value = profile
        value.direction = direction.indexOfSelectedItem == 0 ? .download : .upload
        value.name = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        value.include = include.stringValue
        value.exclude = exclude.stringValue
        value.recursive = recursive.state == .on
        value.maximumBytes = Int64(maximum.stringValue)
        if !maximum.stringValue.isEmpty && (value.maximumBytes ?? -1) < 0 { throw RemoteSyncError.invalidProfile }
        return value
    }

    func controlTextDidChange(_ obj: Notification) { changed() }

    @objc private func changed() {
        let remote: String
        if let server = router().remote.profile(profileID: profile.profileID) {
            let scheme = server.protocolKind == .sftp ? "sftp" : server.tlsMode == .none ? "ftp" : "ftps"
            remote = "\(scheme)://\(server.username)@\(server.host):\(server.port)" + profile.remotePath
        } else {
            remote = profile.profileID + " · " + profile.remotePath
        }
        endpoints.stringValue = direction.indexOfSelectedItem == 0
            ? remote + " → " + profile.localPath : profile.localPath + " → " + remote
        endpoints.toolTip = endpoints.stringValue
        preview = nil
        checked.removeAll()
        table.reloadData()
        apply.isEnabled = false
        message(String(localized: "Manual review only. Preview may read file contents. No files are deleted."))
    }

    @objc private func saveProfile() {
        do {
            let value = try settings()
            try store.saveRemote(value)
            profile = value
            changed()
            message(String(localized: "Profile saved for manual review."))
        } catch { message(String(localized: "Check the profile name, paths and size limit, then try saving again.")) }
    }

    @objc private func scan() {
        changed()
        guard let value = try? settings() else {
            message(String(localized: "Enter a nonnegative byte limit or leave it blank."))
            return
        }
        let provider = router().remote
        busy(true)
        message(String(localized: "Comparing files…"))
        work = Task { [weak self, store] in
            defer { self?.work = nil; self?.busy(false) }
            do {
                let plan = try await provider.previewSync(value, store: store)
                try Task.checkCancellation()
                guard let self else { return }
                preview = plan
                table.isEnabled = true
                table.reloadData()
                summary()
            } catch {
                if Task.isCancelled { self?.message(String(localized: "Operation cancelled.")) }
                else if error as? RemoteSyncError == .disconnected {
                    self?.message(String(localized: "Connect the saved server profile, then preview again."))
                } else {
                    self?.message(String(localized: "Cannot verify both folders. Check paths, names and server listings. FTP requires MLSD."))
                }
            }
        }
    }

    private func summary() {
        guard let preview else { return }
        let blocked = preview.rows.filter { $0.action == .unsupported || $0.action == .cannotReplace }.count
        message(String.localizedStringWithFormat(String(localized: "Selected %lld · Unsupported %lld · Filtered %lld"),
                                                 checked.count, blocked, preview.filtered))
        apply.isEnabled = !checked.isEmpty && !running
    }

    @objc private func copySelection() {
        guard !running, let preview, (try? settings()) == preview.profile else { changed(); return }
        let failure = String(localized: "The sync could not verify the selection. Check both folders and preview again.")
        let warning = String(localized: "The server accepted the upload. Check the destination and any previous copy before retrying.")
        guard let operation = try? preview.operation(selecting: checked, validationFailure: failure, publicationWarning: warning) else {
            message(String(localized: "Select the new parent folders as well."))
            return
        }
        let alert = NSAlert()
        alert.messageText = String.localizedStringWithFormat(String(localized: "Copy selected items (%lld)?"), checked.count)
        alert.informativeText = endpoints.stringValue + "\n" +
            String(localized: "Replacements keep the previous file under the hidden name shown. Avoid concurrent changes on the server.")
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Copy selected"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        running = true
        busy(true)
        message(String(localized: "Queued. Use Operations to pause or cancel."))
        submit(operation) { [weak self] report in
            guard let self else { return }
            let copied = report.items.filter { item in
                switch item.outcome {
                case .completed, .copied: return true
                default: return false
                }
            }.count
            let count = checked.count
            let other = preview.rows.filter { $0.action != .identical }.count - copied
            running = false
            busy(false)
            // Keep the reviewed paths and previous names visible, but never execute a stale plan again.
            checked.removeAll()
            table.isEnabled = false
            table.reloadData()
            apply.isEnabled = false
            let totals = String.localizedStringWithFormat(String(localized: "Copied %lld of %lld selected · Unchanged or skipped %lld · Filtered %lld"),
                                                          copied, count, other, preview.filtered)
            if !report.succeeded || copied != count {
                let failure = report.items.lazy.compactMap { item -> String? in
                    switch item.outcome {
                    case .failed(let reason), .copied(let reason): return reason
                    default: return nil
                    }
                }.first
                message([failure, String(localized: "Stopped. Check Operations and preview again."), totals]
                    .compactMap { $0 }.joined(separator: " "))
            } else { message(totals) }
        }
    }

    private func busy(_ value: Bool) {
        controls.forEach { $0.isEnabled = !value }
        table.isEnabled = !value
        cancel.isEnabled = !running
        apply.isEnabled = false
    }

    @objc private func stop() {
        if let work { work.cancel() }
        else if !running { close() }
    }

    private func message(_ text: String) {
        status.stringValue = text
        status.toolTip = text
        NSAccessibility.post(element: status, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { preview?.rows.count ?? 0 }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let item = preview?.rows[row] else { return nil }
        let value: String
        switch column?.identifier.rawValue {
        case "run":
            let check = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggle(_:)))
            check.setAccessibilityLabel(item.action.title + " · " + item.path)
            check.tag = row
            check.isEnabled = item.selectable && table.isEnabled && !running
            check.state = checked.contains(item.path) ? .on : .off
            return check
        case "action": value = item.action.title
        case "local": value = item.localBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—"
        case "remote": value = item.remoteBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—"
        case "backup": value = item.previousName ?? ""
        default: value = item.path
        }
        let label = NSTextField(labelWithString: value)
        label.toolTip = value
        label.lineBreakMode = .byTruncatingMiddle
        return label
    }

    @objc private func toggle(_ sender: NSButton) {
        guard !running, table.isEnabled, let item = preview?.rows[sender.tag], item.selectable else { return }
        if sender.state == .on { checked.insert(item.path) } else { checked.remove(item.path) }
        summary()
    }
}

private extension RemoteSyncRow.Action {
    var title: String {
        switch self {
        case .add: String(localized: "Add")
        case .createFolder: String(localized: "Create folder")
        case .replace: String(localized: "Replace")
        case .identical: String(localized: "Equal")
        case .keep: String(localized: "Keep")
        case .unsupported: String(localized: "Skip · Unsupported type")
        case .cannotReplace: String(localized: "Skip · Cannot verify replacement")
        }
    }
}
