import AppKit
import WscommanderCore

@MainActor
final class SyncWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private static var retained: [SyncWindowController] = []
    private let store: SyncProfileStore
    private var currentPanes: SyncProfile
    private let refresh: () -> Void
    private var profiles: [SyncProfile] = []
    private var plan: SyncPreview?
    private var work: Task<Void, Never>?
    private var checked = Set<String>()
    private var visible: [SyncRow] = []
    private var controls: [NSControl] = []
    private var pendingKeyLoopUpdate = false
    private let picker = NSPopUpButton()
    private let name = NSTextField()
    private let paths = NSTextField(labelWithString: "")
    private let mode = NSPopUpButton()
    private let method = NSPopUpButton()
    private let recursive = NSButton(checkboxWithTitle: String(localized: "Include subfolders"), target: nil, action: nil)
    private let tolerance = NSTextField()
    private let include = NSTextField()
    private let exclude = NSTextField()
    private let size = NSTextField()
    private let recovery = NSPopUpButton()
    private let versionFolder = NSTextField()
    private let chooseFolder = NSButton()
    private let versions = NSTextField()
    private let days = NSTextField()
    private let custom = NSStackView()
    private var rules: [SyncCategory: NSPopUpButton] = [:]
    private let table = NSTableView()
    private let status = NSTextField(labelWithString: "")
    private var filters: [SyncCategory: NSButton] = [:]
    private let execute = NSButton()
    private let compare = NSButton()
    private let cancel = NSButton()
    private let prune = NSButton(checkboxWithTitle: String(localized: "Trash expired versions"), target: nil, action: nil)

    private let schedule = NSPopUpButton()
    private let when = NSTextField()
    private let watch = NSButton(checkboxWithTitle: String(localized: "Watch folders"), target: nil, action: nil)
    private let delay = NSTextField()
    private let saveSchedule = NSButton()
    typealias Configure = (SyncProfileStore, SyncProfile, SyncSchedule, Int?) async throws -> Void
    var configureAutomation: Configure = SyncServices.configure
    var confirmChanges: (NSAlert) -> Bool = { $0.runModal() == .alertSecondButtonReturn }
    var confirmAutomation: (NSAlert) -> Bool = { $0.runModal() == .alertSecondButtonReturn }

    static func open(left: URL, right: URL, store: SyncProfileStore, profileID: UUID? = nil, refresh: @escaping () -> Void) {
        let controller = SyncWindowController(left: left, right: right, store: store, profileID: profileID, refresh: refresh)
        retained.append(controller)
        controller.showWindow(nil)
    }

    init(left: URL, right: URL, store: SyncProfileStore, profileID: UUID? = nil, refresh: @escaping () -> Void) {
        self.store = store
        self.refresh = refresh
        currentPanes = SyncProfile(name: "", left: left, right: right)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 710),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = String(localized: "Synchronize Directories")
        window.minSize = NSSize(width: 940, height: 620)
        window.delegate = self
        configure(window)
        loadProfiles(select: profileID)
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
        func row(_ views: NSView...) {
            let group = NSStackView(views: views)
            group.spacing = 8
            stack.addArrangedSubview(group)
        }
        func label(_ text: String) -> NSTextField { NSTextField(labelWithString: text) }
        func field(_ field: NSTextField, _ title: String, _ width: CGFloat) -> NSTextField {
            field.setAccessibilityLabel(title)
            field.placeholderString = title
            field.delegate = self
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
            controls.append(field)
            return field
        }
        func setup(_ control: NSControl, _ title: String, _ action: Selector) {
            control.target = self
            control.action = action
            control.setAccessibilityLabel(title)
            if let button = control as? NSButton, !(button is NSPopUpButton) {
                button.title = title
                button.bezelStyle = .rounded
            }
            controls.append(control)
        }
        let save = NSButton()
        setup(picker, String(localized: "Sync profile"), #selector(load))
        picker.widthAnchor.constraint(equalToConstant: 240).isActive = true
        setup(save, String(localized: "Save profile"), #selector(saveProfile))
        name.setAccessibilityIdentifier("sync-name")
        save.setAccessibilityIdentifier("sync-save")
        row(label(String(localized: "Sync profile")), picker, field(name, String(localized: "Profile name"), 230), save)
        paths.maximumNumberOfLines = 2
        paths.lineBreakMode = .byTruncatingMiddle
        paths.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        paths.isSelectable = true
        stack.addArrangedSubview(paths)
        mode.addItems(withTitles: [String(localized: "Update →"), String(localized: "Update ←"),
                                   String(localized: "Mirror →"), String(localized: "Mirror ←"),
                                   String(localized: "Two-way"), String(localized: "Custom")])
        method.addItems(withTitles: [String(localized: "Time and size"), String(localized: "Content (BLAKE3)"),
                                     String(localized: "Size only")])
        setup(mode, String(localized: "Sync mode"), #selector(invalidate))
        setup(method, String(localized: "Compare by"), #selector(invalidate))
        recursive.action = #selector(invalidate)
        recursive.target = self
        controls.append(recursive)
        let seconds = String(localized: "Tolerance in seconds")
        row(label(String(localized: "Sync mode")), mode, method, recursive, label(seconds), field(tolerance, seconds, 64))
        for category in [SyncCategory.leftOnly, .rightOnly, .newerLeft, .newerRight, .conflict] {
            let popup = NSPopUpButton()
            let choices: [SyncRule]
            switch category {
            case .leftOnly: choices = [.skip, .copyRight, .removeLeft]
            case .rightOnly: choices = [.skip, .copyLeft, .removeRight]
            default: choices = [.skip, .copyRight, .copyLeft]
            }
            for choice in choices {
                popup.addItem(withTitle: choice.title)
                popup.lastItem?.representedObject = choice.rawValue
            }
            setup(popup, category.title, #selector(invalidate))
            let group = NSStackView(views: [label(category.title), popup])
            group.orientation = .vertical
            group.alignment = .leading
            custom.addArrangedSubview(group)
            rules[category] = popup
        }
        stack.addArrangedSubview(custom)
        let maximum = String(localized: "Max bytes")
        row(label(String(localized: "Include")), field(include, "*.txt;*.md", 174),
            label(String(localized: "Exclude")), field(exclude, ".git/;*.tmp", 260),
            label(maximum), field(size, maximum, 118))
        include.setAccessibilityLabel(String(localized: "Include"))
        exclude.setAccessibilityLabel(String(localized: "Exclude"))
        let policyLabel = String(localized: "Replaced and removed files")
        recovery.addItems(withTitles: SyncRecoveryPolicy.allCases.map(\.title))
        setup(recovery, policyLabel, #selector(invalidate))
        recovery.setAccessibilityIdentifier("sync-recovery")
        versionFolder.setAccessibilityIdentifier("sync-version-folder")
        setup(chooseFolder, String(localized: "Choose Folder…"), #selector(chooseVersionFolder))
        row(label(policyLabel), recovery, field(versionFolder, String(localized: "Version folder"), 300), chooseFolder)
        versionFolder.placeholderString = ".wscommander-versions"
        versionFolder.toolTip = String(localized: "Leave blank to keep versions under each affected folder.")
        let keep = String(localized: "Max versions"), age = String(localized: "Max days")
        row(label(keep), field(versions, keep, 85), label(age), field(days, age, 85),
            label(String(localized: "Blank limits keep all versions.")))
        let scheduleLabel = String(localized: "Schedule")
        let delayLabel = String(localized: "Delay in seconds")
        schedule.addItems(withTitles: [String(localized: "Off"), String(localized: "Every (minutes)"), String(localized: "Daily at")])
        setup(schedule, scheduleLabel, #selector(updateAutomation))
        schedule.setAccessibilityIdentifier("sync-schedule")
        when.setAccessibilityIdentifier("sync-time")
        delay.setAccessibilityIdentifier("sync-delay")
        watch.setAccessibilityIdentifier("sync-watch")
        watch.setAccessibilityLabel(watch.title)
        watch.target = self
        watch.action = #selector(updateAutomation)
        controls.append(watch)
        setup(saveSchedule, String(localized: "Apply schedule and watch"), #selector(applyAutomation))
        saveSchedule.setAccessibilityIdentifier("sync-apply-schedule")
        row(label(scheduleLabel), schedule, field(when, String(localized: "Minutes or HH:mm"), 80),
            watch, label(delayLabel), field(delay, delayLabel, 58), saveSchedule)
        let categories: [SyncCategory] = [.leftOnly, .rightOnly, .conflict, .equal]
        let filterRow = NSStackView()
        for category in categories {
            let title = category == .conflict ? String(localized: "Different") : category.title
            let check = NSButton(checkboxWithTitle: title, target: self, action: #selector(reload))
            check.state = .on
            filters[category] = check
            filterRow.addArrangedSubview(check)
            controls.append(check)
        }
        filterRow.addArrangedSubview(prune)
        prune.action = #selector(summary)
        prune.target = self
        controls.append(prune)
        stack.addArrangedSubview(filterRow)
        for (id, title, width) in [("selected", String(localized: "Run"), 60),
                                   ("category", String(localized: "Difference"), 152),
                                   ("action", String(localized: "Action"), 172),
                                   ("path", String(localized: "Relative Path"), 544)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = CGFloat(width)
            table.addTableColumn(column)
        }
        table.delegate = self
        table.dataSource = self
        table.rowHeight = 24
        table.setAccessibilityIdentifier("utility-sync-results-table")
        table.setAccessibilityLabel(String(localized: "Directory synchronization preview"))
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        stack.addArrangedSubview(scroll)
        status.setAccessibilityLabel(String(localized: "Synchronization summary"))
        status.lineBreakMode = .byTruncatingMiddle
        stack.addArrangedSubview(status)
        for view in [paths, scroll, status] { view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -36).isActive = true }
        setup(compare, String(localized: "Preview"), #selector(preview))
        compare.setAccessibilityIdentifier("sync-preview")
        setup(execute, String(localized: "Synchronize"), #selector(apply))
        execute.setAccessibilityIdentifier("utility-sync-execute")
        cancel.title = String(localized: "Cancel")
        cancel.bezelStyle = .rounded
        cancel.target = self
        cancel.action = #selector(stop)
        cancel.keyEquivalent = "\u{1b}"
        row(compare, execute, cancel)
        window.initialFirstResponder = picker
        window.defaultButtonCell = compare.cell as? NSButtonCell
    }

    private func loadProfiles(select id: UUID? = nil) {
        do {
            profiles = try store.profiles()
            picker.removeAllItems()
            picker.addItem(withTitle: String(localized: "Current panes"))
            for profile in profiles {
                picker.menu?.addItem(withTitle: profile.name, action: nil, keyEquivalent: "")
            }
            picker.selectItem(at: id.flatMap { uuid in profiles.firstIndex { $0.id == uuid }.map { $0 + 1 } } ?? 0)
            load()
        } catch { failure(error) }
    }

    private var selectedProfile: SyncProfile {
        let index = picker.indexOfSelectedItem - 1
        return profiles.indices.contains(index) ? profiles[index] : currentPanes
    }

    @objc private func load() {
        let p = selectedProfile
        name.stringValue = p.name
        paths.stringValue = String(localized: "Left") + "   " + p.left.path
            + "\n" + String(localized: "Right") + "   " + p.right.path
        paths.toolTip = paths.stringValue
        mode.selectItem(at: SyncMode.allCases.firstIndex(of: p.mode)!)
        method.selectItem(at: SyncMethod.allCases.firstIndex(of: p.method)!)
        recursive.state = p.recursive ? .on : .off
        tolerance.stringValue = String(p.tolerance)
        include.stringValue = p.include
        exclude.stringValue = p.exclude
        size.stringValue = p.maximumBytes.map(String.init) ?? ""
        recovery.selectItem(at: SyncRecoveryPolicy.allCases.firstIndex(of: p.recoveryPolicy)!)
        versionFolder.stringValue = p.versionFolder?.path ?? ""
        versions.stringValue = p.maximumVersions.map(String.init) ?? ""
        days.stringValue = p.maximumDays.map(String.init) ?? ""
        for (category, popup) in rules {
            let rule = p.rules[category] ?? .skip
            popup.selectItem(at: max(0, popup.indexOfItem(withRepresentedObject: rule.rawValue)))
        }
        let grant = try? store.automation(p.id)
        switch grant?.schedule ?? .off {
        case .off: schedule.selectItem(at: 0); when.stringValue = ""
        case .interval(let minutes): schedule.selectItem(at: 1); when.stringValue = String(minutes)
        case .daily(let hour, let minute):
            schedule.selectItem(at: 2)
            when.stringValue = String(format: "%02d:%02d", hour, minute)
        }
        watch.state = grant?.debounce == nil ? .off : .on
        delay.stringValue = String(grant?.debounce ?? 10)
        invalidate()
        if let grant, grant.profile != p {
            status.stringValue = String(localized: "Profile changed. Apply the schedule and watch again to resume.")
        }
    }

    @objc private func updateAutomation() {
        let saved = picker.indexOfSelectedItem > 0 && work == nil
        for control in [schedule, watch, saveSchedule] { control.isEnabled = saved }
        when.isEnabled = saved && schedule.indexOfSelectedItem != 0
        delay.isEnabled = saved && watch.state == .on
        when.placeholderString = schedule.indexOfSelectedItem == 2 ? "09:00" : "60"
        updateKeyLoop()
    }

    @objc private func applyAutomation() {
        guard work == nil, picker.indexOfSelectedItem > 0 else { return }
        let profile = selectedProfile
        let frequency: SyncSchedule
        switch schedule.indexOfSelectedItem {
        case 0: frequency = .off
        case 1:
            guard let minutes = Int(when.stringValue), (1...1440).contains(minutes) else {
                failure(SyncRunError.invalidSchedule); return
            }
            frequency = .interval(minutes: minutes)
        default:
            let parts = when.stringValue.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
                  (0...23).contains(hour), (0...59).contains(minute) else { failure(SyncRunError.invalidSchedule); return }
            frequency = .daily(hour: hour, minute: minute)
        }
        let seconds = watch.state == .on ? Int(delay.stringValue) : nil
        if watch.state == .on && !(1...3600).contains(seconds ?? 0) { failure(SyncRunError.invalidSchedule); return }
        if frequency != .off || seconds != nil {
            guard (try? settings()) == profile else { failure(SyncFailure.missingProfile); return }
            let alert = NSAlert()
            alert.messageText = String(localized: "Allow automatic sync?")
            alert.informativeText = profile.name + "\n" + paths.stringValue + "\n\n" +
                String(localized: "Only new items are copied. Schedules use a LaunchAgent even when the app is closed. Watching requires the app to stay open.")
            alert.addButton(withTitle: String(localized: "Cancel"))
            alert.addButton(withTitle: String(localized: "Allow automatic sync"))
            guard confirmAutomation(alert) else { return }
        }
        busy(true)
        work = Task {
            do {
                try await configureAutomation(store, profile, frequency, seconds)
                (NSApp.delegate as? AppDelegate)?.syncWatches.reload()
                busy(false)
                status.stringValue = String(localized: "Schedule and watch saved.")
            } catch { busy(false); failure(error) }
        }
    }

    @objc private func chooseVersionFolder() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Version folder")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        versionFolder.stringValue = url.path
        invalidate()
    }

    private func settings() throws -> SyncProfile {
        var p = selectedProfile
        p.name = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        p.mode = SyncMode.allCases[mode.indexOfSelectedItem]
        p.method = SyncMethod.allCases[method.indexOfSelectedItem]
        p.recursive = recursive.state == .on
        guard let seconds = Double(tolerance.stringValue) else { throw SyncFailure.invalidProfile }
        p.tolerance = seconds
        p.include = include.stringValue
        p.exclude = exclude.stringValue
        func limit(_ field: NSTextField) throws -> Int? {
            guard !field.stringValue.isEmpty else { return nil }
            guard let value = Int(field.stringValue), value > 0 else { throw SyncFailure.invalidProfile }
            return value
        }
        p.maximumBytes = try limit(size).map(Int64.init)
        p.recoveryPolicy = SyncRecoveryPolicy.allCases[recovery.indexOfSelectedItem]
        let versioning = p.recoveryPolicy == .versioning
        let folder = versionFolder.stringValue
        if versioning && !folder.isEmpty {
            guard folder.hasPrefix("/") else { throw SyncFailure.unsafeHistory }
            p.versionFolder = URL(fileURLWithPath: folder, isDirectory: true)
        } else { p.versionFolder = nil }
        p.maximumVersions = versioning ? try limit(versions) : nil
        p.maximumDays = versioning ? try limit(days) : nil
        for (category, popup) in rules {
            let choice = (popup.selectedItem?.representedObject as? String).flatMap(SyncRule.init)
            if choice != .skip || p.rules[category] != nil { p.rules[category] = choice }
        }
        return p
    }

    @objc private func saveProfile() {
        do {
            let p = try settings()
            if try store.automation(p.id) != nil {
                status.stringValue = String(localized: "Turn off the schedule and watch before editing this profile.")
                return
            }
            try store.save(p)
            if p.id == currentPanes.id { currentPanes = SyncProfile(name: "", left: p.left, right: p.right) }
            loadProfiles(select: p.id)
            status.stringValue = String(localized: "Profile saved.")
        } catch { failure(error) }
    }

    func controlTextDidChange(_ obj: Notification) { invalidate() }
    @objc private func invalidate() {
        updateAutomation()
        let versioning = recovery.indexOfSelectedItem == SyncRecoveryPolicy.allCases.firstIndex(of: .versioning)
        for control in [versionFolder, chooseFolder, versions, days] as [NSControl] { control.isEnabled = versioning }
        custom.isHidden = mode.indexOfSelectedItem != SyncMode.allCases.firstIndex(of: .custom)
        plan = nil
        checked.removeAll()
        prune.state = .off
        reload()
        status.stringValue = String(localized: "Preview changes before synchronizing. Save a profile for two-way sync or retention.")
    }

    @objc private func preview() {
        guard work == nil else { return }
        do {
            let profile = try settings()
            invalidate()
            busy(true)
            let store = self.store
            let task = Task.detached(priority: .userInitiated) { try DirectorySync().preview(profile, store: store) }
            work = Task {
                let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
                busy(false)
                switch result {
                case .success(let preview): show(preview)
                case .failure(let error): failure(error)
                }
            }
        } catch { failure(error) }
    }

    func show(_ preview: SyncPreview) {
        plan = preview
        checked = Set(preview.rows.filter { !$0.replacesOrRemoves && $0.action != .skip }.map(\.path))
        reload()
    }

    private func busy(_ value: Bool) {
        controls.forEach { $0.isEnabled = !value }
        table.isEnabled = !value
        if value { status.stringValue = String(localized: "Working…") }
        else { work = nil; invalidate() }
    }

    @objc private func stop() {
        if let work { work.cancel() } else { window?.close() }
    }

    @objc private func reload() {
        visible = plan?.rows.filter { row in
            let group: SyncCategory = [.leftOnly, .rightOnly, .equal].contains(row.category) ? row.category : .conflict
            return filters[group]?.state == .on
        } ?? []
        table.reloadData()
        summary()
        updateKeyLoop()
    }

    func windowDidBecomeKey(_ notification: Notification) { updateKeyLoop() }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        guard !pendingKeyLoopUpdate else { return }
        pendingKeyLoopUpdate = true
        DispatchQueue.main.async { [weak self] in
            self?.updateKeyLoop()
            self?.pendingKeyLoopUpdate = false
        }
    }

    private func updateKeyLoop() {
        guard let window, let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        // AppKit creates row controls lazily, sometimes after windowDidBecomeKey. Materialize
        // just the visible rows before connecting the loop, even when showing several windows.
        let range = table.rows(in: table.visibleRect)
        var rowControls: [NSView] = []
        if range.location != NSNotFound {
            for row in range.location..<NSMaxRange(range) where visible.indices.contains(row) {
                for column in [0, 2] {
                    if let control = table.view(atColumn: column, row: row, makeIfNecessary: true) as? NSButton,
                       control.isEnabled { rowControls.append(control) }
                }
            }
        }
        var order: [NSView] = []
        func visit(_ view: NSView) {
            guard !view.isHidden else { return }
            if let control = view as? NSControl, !(control is NSScroller),
               control.isEnabled && control.acceptsFirstResponder { order.append(control) }
            view.subviews.forEach(visit)
        }
        visit(content)
        for view in rowControls where !order.contains(view) { order.append(view) }
        guard let first = order.first else { return }
        window.initialFirstResponder = first
        for (control, next) in zip(order, order.dropFirst()) { control.nextKeyView = next }
        order.last?.nextKeyView = first
    }

    private var selection: Set<String> {
        let choices = checked.intersection(visible.map(\.path))
        return Set(visible.filter { $0.selected(by: choices) }.map(\.path))
    }

    @objc private func summary() {
        let count = plan?.expiredVersions ?? 0
        prune.isEnabled = count > 0
        let paths = selection
        execute.isEnabled = plan != nil && (!paths.isEmpty || plan?.profile.mode == .twoWay || (count > 0 && prune.state == .on))
        let conflicts = visible.filter { $0.category == .conflict && $0.action == .skip }.count
        status.stringValue = String(localized: "Selected \(paths.count) · Conflicts \(conflicts) · Expired versions \(count)")
    }

    @objc private func apply() {
        guard let plan, work == nil, (try? settings()) == plan.profile else { invalidate(); return }
        let selected = selection
        let pruning = prune.isEnabled && prune.state == .on
        let destructive = visible.filter { selected.contains($0.path) && $0.replacesOrRemoves }
        if pruning || !destructive.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Apply the selected replacements and removals?")
            let removed = destructive.filter { $0.action == .removeLeft || $0.action == .removeRight }.count
            let replaced = destructive.count - removed
            var details = [paths.stringValue, String(localized: "Replacements: \(replaced) · Removals: \(removed)")]
            let policy = plan.profile.recoveryPolicy
            switch policy {
            case .versioning:
                if let folder = plan.profile.versionFolder {
                    details.append(String(localized: "Previous files move to \(folder.path). Only empty folders can be removed."))
                } else {
                    details.append(String(localized: "Previous files move to .wscommander-versions in the affected folder. Only empty folders can be removed."))
                }
            case .trash:
                details.append(String(localized: "Previous files and empty folders move to the Trash. If Trash is unavailable, sync stops."))
            case .permanent:
                details.append(String(localized: "Previous files and removed empty folders will be permanently deleted. You cannot undo this."))
            }
            if pruning { details.append(String(localized: "Expired versions will move to the Trash.")) }
            alert.informativeText = details.joined(separator: "\n\n")
            alert.addButton(withTitle: String(localized: "Cancel"))
            let proceed = alert.addButton(withTitle: policy == .permanent ? String(localized: "Permanently delete") : String(localized: "Synchronize"))
            proceed.hasDestructiveAction = policy == .permanent
            guard confirmChanges(alert) else { return }
        }
        busy(true)
        work = Task {
            defer { refresh() }
            do {
                let count = try await DirectorySync().apply(plan, selecting: selected, prune: pruning)
                busy(false)
                status.stringValue = String(localized: "Completed operations: \(count)")
            } catch { busy(false); failure(error) }
        }
    }

    private func failure(_ error: Error) {
        switch error {
        case SyncRunError.invalidSchedule:
            status.stringValue = String(localized: "Use 1–1440 minutes or a time from 00:00 to 23:59. Set the delay to 1–3600 seconds.")
        case is SyncRunError:
            status.stringValue = String(localized: "Could not apply automatic sync. Check the saved profile, folders and LaunchAgents.")
        case SyncFailure.invalidProfile: status.stringValue = String(localized: "Check the profile name, folders and numeric limits.")
        case SyncFailure.unsafeRoots: status.stringValue = String(localized: "Choose separate, unchanged folders outside protected locations.")
        case SyncFailure.unsafeHistory:
            status.stringValue = String(localized: "Choose an existing, separate version folder on the same volume as the files it protects.")
        case SyncFailure.recoveryKept(let path):
            status.stringValue = String(localized: "Could not restore the previous file. Check the recovery path: \(path)")
        case SyncFailure.missingProfile: status.stringValue = String(localized: "Save this profile before previewing.")
        case SyncFailure.missingParent(let path): status.stringValue = String(localized: "Select the parent folder too. \(path)")
        case SyncFailure.hardLinkedTarget(let path):
            status.stringValue = String(localized: "Cannot preserve an independent version of a hard-linked file. \(path)")
        case SyncFailure.busy: status.stringValue = String(localized: "Another sync is running.")
        case SyncFailure.changed(let path), SyncFailure.unsupported(let path):
            status.stringValue = String(localized: "Changed or unsupported item. Preview again. \(path)")
        case is CancellationError: status.stringValue = String(localized: "Cancelled")
        default: status.stringValue = error.localizedDescription
        }
        status.toolTip = status.stringValue
    }

    func numberOfRows(in tableView: NSTableView) -> Int { visible.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard visible.indices.contains(row) else { return nil }
        let item = visible[row]
        switch tableColumn?.identifier.rawValue {
        case "selected":
            let check = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggle(_:)))
            check.identifier = NSUserInterfaceItemIdentifier("sync-row-check")
            check.setAccessibilityLabel(String(localized: "Synchronize \(item.path)") + " · " + item.actionTitle)
            check.state = item.selected(by: checked) ? .on : .off
            check.isEnabled = item.action != .skip && !item.isRestorationParent
            check.tag = row
            return check
        case "category": return NSTextField(labelWithString: item.category.title)
        case "action":
            if plan?.profile.mode == .twoWay, !item.resolutions.isEmpty {
                let popup = NSPopUpButton()
                popup.controlSize = .small
                popup.addItems(withTitles: item.resolutions.map(\.title))
                popup.selectItem(at: item.resolutions.firstIndex(of: item.action) ?? 0)
                popup.setAccessibilityLabel(item.category.title + " · " + item.path)
                popup.tag = row
                popup.target = self
                popup.action = #selector(resolve(_:))
                return popup
            }
            let label = NSTextField(labelWithString: item.actionTitle)
            if item.replacesOrRemoves { label.textColor = .systemOrange }
            return label
        default:
            let text = item.renamedFrom.map { $0 + " → " + item.path } ?? item.path
            let label = NSTextField(labelWithString: text)
            label.toolTip = text
            return label
        }
    }
    @objc private func resolve(_ sender: NSPopUpButton) {
        let item = visible[sender.tag]
        let choice = item.resolutions[sender.indexOfSelectedItem]
        plan?.resolve(item.path, with: choice)
        if choice == .skip { checked.remove(item.path) } else { checked.insert(item.path) }
        reload()
    }

    @objc private func toggle(_ sender: NSButton) {
        let path = visible[sender.tag].path
        if sender.state == .on { checked.insert(path) } else { checked.remove(path) }
        if visible[sender.tag].category == .conflict { reload() } else { summary() }
    }
}

private extension SyncRow {
    var actionTitle: String {
        switch action {
        case .copyLeft where replacesOrRemoves: return String(localized: "Replace left")
        case .copyRight where replacesOrRemoves: return String(localized: "Replace right")
        default: return action.title
        }
    }
}

private extension SyncRecoveryPolicy {
    var title: String {
        switch self {
        case .versioning: return String(localized: "Keep versions")
        case .trash: return String(localized: "Move to Trash")
        case .permanent: return String(localized: "Permanently delete")
        }
    }
}

private extension SyncRule {
    var title: String {
        switch self {
        case .skip: return String(localized: "Skip")
        case .copyRight: return String(localized: "Copy →")
        case .copyLeft: return String(localized: "Copy ←")
        case .removeLeft: return String(localized: "Remove left")
        case .removeRight: return String(localized: "Remove right")
        }
    }
}

private extension SyncCategory {
    var title: String {
        switch self {
        case .leftOnly: return String(localized: "Left only")
        case .rightOnly: return String(localized: "Right only")
        case .equal: return String(localized: "Equal")
        case .conflict: return String(localized: "Conflict")
        case .incompatible: return String(localized: "Type mismatch")
        case .newerLeft: return String(localized: "Newer left")
        case .newerRight: return String(localized: "Newer right")
        case .deletedLeft: return String(localized: "Deleted left")
        case .deletedRight: return String(localized: "Deleted right")
        }
    }
}
