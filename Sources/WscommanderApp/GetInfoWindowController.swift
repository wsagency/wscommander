import AppKit
import UniformTypeIdentifiers
import WscommanderCore

@MainActor
extension AppDelegate {
    func showGetInfo() {
        let pane = activePane
        let entries = pane.selectedEntries.filter { $0.name != ".." }
        guard let first = entries.first else { return }
        let tab = pane.tabs.activeID
        let location = pane.navigation.location
        let controller = GetInfoWindowController(entries: entries, location: pane.infoLocation(for: first),
                                                 allowingRename: pane.currentCapabilities.contains(.rename))
        controller.onRename = { [weak self] source, name in
            guard let self else { return }
            operationPresenter.renameInteractively(source, to: name, settings: settingsCoordinator.settings.operations,
                                                    in: window) { [weak self] report in
                self?.finishInteractiveRename(report, tab: tab, location: location)
            }
        }
        controller.onFlagsChanged = { [weak self] url in
            guard let self else { return }
            let parent = PaneLocation.local(url.deletingLastPathComponent().standardizedFileURL)
            for candidate in [leftPane, rightPane].compactMap({ $0 }) where !candidate.isListingInProgress {
                if candidate.navigation.location == parent || candidate.showsRenameOrigin(tab: tab, location: location) {
                    candidate.refresh(origin: .ambient)
                }
            }
        }
        getInfoWindowController?.close()
        getInfoWindowController = controller
        controller.onClose = { [weak self, weak controller] in
            if self?.getInfoWindowController === controller { self?.getInfoWindowController = nil }
        }
        WindowCentering.center(controller.window, on: window)
        controller.showWindow(nil)
    }
}

/// A fixed selection, independent of subsequent navigation or changes to the marks.
@MainActor
final class GetInfoWindowController: NSWindowController, NSWindowDelegate {
    var onRename: ((InteractiveRenameSource, String) -> Void)?
    var onFlagsChanged: ((URL) -> Void)?
    var onClose: (() -> Void)?

    private let entries: [PaneEntry]
    private let allowingRename: Bool
    private var item: LocalItemInfo?
    private var readTask: Task<Void, Never>?
    private var sizeTask: Task<Void, Never>?
    private var digestTask: Task<Void, Never>?
    private var iconTask: Task<Void, Never>?
    private let stack = NSStackView()
    private let nameField = NSTextField()
    private let icon = NSImageView()
    private let rename = NSButton(title: String(localized: "Rename"), target: nil, action: nil)
    private let hidden = NSButton(checkboxWithTitle: String(localized: "Hidden"), target: nil, action: nil)
    private let locked = NSButton(checkboxWithTitle: String(localized: "Locked"), target: nil, action: nil)
    private let calculate = NSButton(title: String(localized: "Calculate"), target: nil, action: nil)
    private let algorithm = NSPopUpButton()
    private let algorithms: [ChecksumAlgorithm] = [.sha256, .blake3, .crc32]
    private var fields: [String: NSTextField] = [:]
    private var focusOrder: [NSView] = []

    init(entries: [PaneEntry], location: String, allowingRename: Bool = false) {
        precondition(!entries.isEmpty)
        self.entries = entries
        self.allowingRename = allowingRename
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 530, height: 480),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = String(localized: "Get Info")
        window.autorecalculatesKeyViewLoop = false
        buildContent(in: window, location: location)
        load()
    }

    required init?(coder: NSCoder) { nil }

    func windowWillClose(_ notification: Notification) {
        readTask?.cancel()
        sizeTask?.cancel()
        digestTask?.cancel()
        iconTask?.cancel()
        onClose?()
    }

    private func addRow(_ views: [NSView]) {
        let row = NSStackView(views: views)
        row.alignment = .centerY
        row.spacing = 10
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalToConstant: 490).isActive = true
    }

    private func separator() {
        let line = NSBox()
        line.boxType = .separator
        stack.addArrangedSubview(line)
        line.widthAnchor.constraint(equalToConstant: 490).isActive = true
    }

    private func row(_ key: String, _ label: String, _ text: String = "—", trailing: [NSView] = []) {
        let title = NSTextField(labelWithString: label)
        title.textColor = .secondaryLabelColor
        title.alignment = .right
        title.widthAnchor.constraint(equalToConstant: 125).isActive = true
        let value = NSTextField(labelWithString: text)
        value.lineBreakMode = .byTruncatingMiddle
        value.setContentHuggingPriority(.defaultLow, for: .horizontal)
        value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        value.setAccessibilityLabel(label)
        value.setAccessibilityIdentifier("info-" + key)
        value.toolTip = text
        fields[key] = value
        addRow([title, value] + trailing)
    }

    private func set(_ key: String, _ text: String?) {
        fields[key]?.stringValue = text ?? "—"
        fields[key]?.toolTip = text
    }

    private func button(_ control: NSButton, _ id: String, _ action: Selector) {
        control.target = self
        control.action = action
        control.setAccessibilityIdentifier("info-" + id)
        control.setAccessibilityLabel(control.title)
        focusOrder.append(control)
    }

    private func buildContent(in window: NSWindow, location: String) {
        let first = entries[0]
        let single = entries.count == 1
        let local: Bool
        if case .local = first.reference { local = true } else { local = false }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        let selection = PaneContextMenuSelection(entries: entries)
        let title = single ? first.name : String(localized: "Selected items") + " · " + entries.count.formatted()
        nameField.stringValue = title
        nameField.font = .systemFont(ofSize: 16, weight: .semibold)
        nameField.setAccessibilityLabel(String(localized: "Name"))
        nameField.setAccessibilityIdentifier("info-name")
        nameField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameField.lineBreakMode = .byTruncatingMiddle
        nameField.isEditable = false
        nameField.isBezeled = false
        nameField.drawsBackground = false
        icon.image = NSImage(systemSymbolName: single ? (first.kind == .directory ? "folder" : "doc") : "square.stack",
                             accessibilityDescription: title)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityLabel(title)
        icon.widthAnchor.constraint(equalToConstant: 42).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 42).isActive = true
        if single && local && allowingRename && first.kind != .symbolicLink {
            focusOrder.append(nameField)
            button(rename, "rename", #selector(renameItem))
            rename.isEnabled = false
            addRow([icon, nameField, rename])
        } else {
            addRow([icon, nameField])
        }
        row("location", String(localized: "Location"), location)
        if single {
            let kind: String = switch first.kind {
            case .directory: String(localized: "Folder")
            case .file: String(localized: "File")
            case .symbolicLink: String(localized: "Symbolic Link")
            }
            row("kind", String(localized: "Kind"), kind)
        } else {
            row("files", String(localized: "Files"), selection.fileCount.formatted())
            row("folders", String(localized: "Folders"), selection.folderCount.formatted())
        }
        separator()
        let copy = NSButton(title: single ? String(localized: "Copy Path") : String(localized: "Copy Paths"), target: nil, action: nil)
        button(copy, "copy", #selector(copyPaths))
        row("path", String(localized: "Path"), single ? Self.path(first) : title, trailing: [copy])
        row("size", String(localized: "Size"), String(localized: "Calculating…"))
        if local {
            row("allocated", String(localized: "On disk"))
            if selection.hasFolders { row("contents", String(localized: "Folder contents")) }
        }
        if single {
            if local { row("created", String(localized: "Created")) }
            row("modified", String(localized: "Modified"), first.modifiedAt.map(Self.date) ?? "—")
            if local { row("added", String(localized: "Date Added")) }
        }
        if local {
            separator()
            row("permissions", String(localized: "Permissions"))
            if single {
                row("owner", String(localized: "Owner"))
                row("group", String(localized: "Group"))
            }
            row("tags", String(localized: "Finder Tags"))
            if single && first.kind != .symbolicLink {
                button(locked, "locked", #selector(changeFlags(_:)))
                button(hidden, "hidden", #selector(changeFlags(_:)))
                locked.isEnabled = false
                hidden.isEnabled = false
                addRow([NSView(), locked, hidden])
            }
            if single && first.kind == .file {
                row("application", String(localized: "Open With"))
                separator()
                algorithm.addItems(withTitles: ["SHA-256", "BLAKE3", "CRC-32"])
                algorithm.setAccessibilityLabel(String(localized: "Checksum algorithm"))
                algorithm.setAccessibilityIdentifier("info-algorithm")
                algorithm.target = self
                algorithm.action = #selector(resetDigest)
                focusOrder.append(algorithm)
                button(calculate, "calculate", #selector(calculateDigest))
                calculate.isEnabled = false
                addRow([algorithm, NSView(), calculate])
                row("digest", String(localized: "Checksum"))
                if let digest = fields["digest"] {
                    digest.isSelectable = true
                    digest.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                    focusOrder.append(digest)
                }
            }
        } else if let attributes = first.attributes, single, !attributes.isEmpty {
            row("attributes", String(localized: "Attributes"), attributes)
        }
        let status = NSTextField(labelWithString: "")
        status.setAccessibilityLabel(String(localized: "Status"))
        status.setAccessibilityIdentifier("info-status")
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        fields["status"] = status
        addRow([status])
        window.contentView = stack
        window.setContentSize(stack.fittingSize)
        window.initialFirstResponder = copy
        for (index, control) in focusOrder.enumerated() {
            control.nextKeyView = focusOrder[(index + 1) % focusOrder.count]
        }
    }

    private static func path(_ entry: PaneEntry) -> String {
        switch entry.reference {
        case .local(let url): url.path
        case .remote(_, let path): path
        case .archive(let archive, let path): archive.path + "!/" + path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
    }

    private static func date(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .standard) }

    @objc private func copyPaths() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entries.map(Self.path).joined(separator: "\n"), forType: .string)
    }

    private func load() {
        let first = entries[0]
        guard case .local = first.reference else {
            var bytes: UInt64 = 0
            for entry in entries {
                guard entry.kind != .directory, let size = entry.size, size <= UInt64.max - bytes else {
                    set("size", String(localized: "Unavailable"))
                    return
                }
                bytes += size
            }
            set("size", Self.formatBytes(bytes))
            return
        }
        if entries.count == 1 {
            readTask = Task { [weak self, allowingRename] in
                do {
                    let info = try await LocalItemInfo(entry: first, allowingRename: allowingRename)
                    guard !Task.isCancelled else { return }
                    self?.display(info)
                } catch {
                    self?.set("size", nil)
                    self?.showError(error)
                }
            }
        }
        if entries.count > 1 || first.kind == .directory {
            sizeTask = Task.detached(priority: .utility) { [weak self, entries] in
                let summary = LocalSelectionInfo(entries)
                guard !Task.isCancelled else { return }
                await self?.display(summary)
            }
        }
    }

    private static func formatBytes(_ bytes: UInt64) -> String {
        let exact = bytes.formatted() + " B"
        guard bytes >= 1_000 else { return exact }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file) + " (\(exact))"
    }

    private static func permissions(_ mode: UInt16) -> String {
        var symbols = Array("rwxrwxrwx")
        for index in symbols.indices where mode & (0o400 >> index) == 0 { symbols[index] = "-" }
        for (index, special) in [(2, 0o4000), (5, 0o2000), (8, 0o1000)] where Int(mode) & special != 0 {
            symbols[index] = index == 8 ? (symbols[index] == "x" ? "t" : "T") : (symbols[index] == "x" ? "s" : "S")
        }
        return String(symbols) + String(format: " (%04o)", mode)
    }

    private func display(_ summary: LocalSelectionInfo) {
        set("size", Self.formatBytes(summary.bytes))
        set("allocated", Self.formatBytes(summary.allocated))
        set("contents", summary.contents.formatted())
        if entries.count > 1 {
            set("permissions", summary.modes.sorted().map(Self.permissions).joined(separator: ", "))
            set("tags", summary.tags.isEmpty ? "—" : summary.tags.sorted().joined(separator: ", "))
        }
        if summary.incomplete { set("status", String(localized: "Some items could not be counted.")) }
    }

    private func display(_ info: LocalItemInfo) {
        item = info
        let attrs = info.attributes
        if !info.isDirectory {
            set("size", Self.formatBytes(UInt64(clamping: info.bytes)))
            set("allocated", Self.formatBytes(UInt64(clamping: info.allocated)))
        }
        set("created", Self.date(attrs.creationDate))
        set("modified", Self.date(attrs.modificationDate))
        set("added", info.dateAdded.map(Self.date))
        set("permissions", Self.permissions(attrs.permissions))
        set("owner", info.owner)
        set("group", info.group)
        set("tags", attrs.tags?.isEmpty == false ? attrs.tags?.joined(separator: ", ") : nil)
        locked.state = attrs.isLocked ? .on : .off
        hidden.state = attrs.isHidden ? .on : .off
        locked.isEnabled = info.canChangeFlags
        hidden.isEnabled = info.canChangeFlags && !attrs.isLocked
        nameField.isEditable = info.renameSource != nil
        nameField.isBezeled = nameField.isEditable
        nameField.drawsBackground = nameField.isEditable
        rename.isEnabled = nameField.isEditable
        calculate.isEnabled = info.isRegularFile && digestTask == nil
        guard !attrs.isSymbolicLink else { return }
        let url = info.url
        if iconTask == nil {
            iconTask = Task.detached(priority: .utility) { [weak self] in
                let image = NSWorkspace.shared.icon(forFile: url.path)
                let app = info.isRegularFile ? NSWorkspace.shared.urlForApplication(toOpen: url) : nil
                guard !Task.isCancelled else { return }
                await self?.display(icon: image, application: app)
            }
        }
        let type = info.contentType ?? (info.isDirectory ? UTType.folder : UTType(filenameExtension: url.pathExtension) ?? .data)
        set("kind", [type.localizedDescription, type.identifier].compactMap { $0 }.joined(separator: " · "))
    }

    private func display(icon image: NSImage, application: URL?) {
        icon.image = image
        set("application", application?.deletingPathExtension().lastPathComponent)
    }

    @objc private func renameItem() {
        guard let source = item?.renameSource, let onRename else { return }
        let name = nameField.stringValue
        guard !name.utf8.elementsEqual(entries[0].name.utf8) else { return }
        do { try source.validateName(name) }
        catch { showError(error); return }
        close()
        onRename(source, name)
    }

    @objc private func changeFlags(_ sender: NSButton) {
        guard let item else { return }
        digestTask?.cancel()
        digestTask = nil
        algorithm.isEnabled = true
        resetDigest()
        let value = sender.state == .on
        let newHidden = sender === hidden ? value : nil
        let newLocked = sender === locked ? value : nil
        hidden.isEnabled = false
        locked.isEnabled = false
        rename.isEnabled = false
        calculate.isEnabled = false
        set("status", "")
        readTask = Task.detached(priority: .userInitiated) { [weak self, entries, allowingRename] in
            do {
                try item.changeFlags(hidden: newHidden, locked: newLocked)
                await self?.onFlagsChanged?(item.url)
                let updated = try await LocalItemInfo(entry: entries[0], allowingRename: allowingRename, replacing: item)
                guard !Task.isCancelled else { return }
                await self?.display(updated)
            } catch {
                guard !Task.isCancelled else { return }
                await self?.display(item)
                await self?.showError(error)
            }
        }
    }

    @objc private func resetDigest() { set("digest", nil) }

    @objc private func calculateDigest() {
        guard let item, item.isRegularFile else { return }
        guard algorithms.indices.contains(algorithm.indexOfSelectedItem) else { return }
        let choice = algorithms[algorithm.indexOfSelectedItem]
        calculate.isEnabled = false
        algorithm.isEnabled = false
        set("digest", String(localized: "Calculating…"))
        digestTask = Task.detached(priority: .utility) { [weak self] in
            let result = Result { try item.digest(choice) }
            guard !Task.isCancelled else { return }
            await self?.finishDigest(result)
        }
    }

    private func finishDigest(_ result: Result<String, Error>) {
        digestTask = nil
        algorithm.isEnabled = true
        calculate.isEnabled = true
        switch result {
        case .success(let value): set("digest", value)
        case .failure(let error): set("digest", nil); showError(error)
        }
    }

    private func showError(_ error: Error) {
        set("status", error.localizedDescription)
        if let status = fields["status"] {
            NSAccessibility.post(element: status, notification: .announcementRequested,
                                 userInfo: [.announcement: error.localizedDescription, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }
}
