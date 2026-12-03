import AppKit
import UniformTypeIdentifiers
import WscommanderCore

@MainActor
final class AppUninstallerWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private static var retainedControllers: [AppUninstallerWindowController] = []

    private let trashURLs: ([URL], @escaping () -> Void) -> Void
    private let applicationLauncher: any ExternalApplicationLaunching
    private let onDidTrash: () -> Void

    private var installedApps: [InstalledApplicationSummary] = []
    private var currentApplicationURL: URL?
    private var currentPlan: AppUninstallPlan?
    private var selectedArtifactIDs: Set<String> = []
    private var scanTask: Task<Void, Never>?
    private var discoveryTask: Task<Void, Never>?

    private let appPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let chooseButton = NSButton()
    private let rescanButton = NSButton()

    private let appIconView = NSImageView()
    private let appNameLabel = NSTextField(labelWithString: "")
    private let appMetaLabel = NSTextField(labelWithString: "")

    private let bannerContainer = NSStackView()
    private let bannerLabel = NSTextField(wrappingLabelWithString: "")
    private let quitAppButton = NSButton()

    private let tableView = NSTableView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let progressIndicator = NSProgressIndicator()

    private let selectRecommendedButton = NSButton()
    private let selectAllButton = NSButton()
    private let selectNoneButton = NSButton()
    private let revealButton = NSButton()
    private let trashButton = NSButton()

    static func open(initialApplicationURL: URL?,
                     trashURLs: @escaping ([URL], @escaping () -> Void) -> Void,
                     applicationLauncher: any ExternalApplicationLaunching,
                     onDidTrash: @escaping () -> Void) {
        let controller = AppUninstallerWindowController(
            initialApplicationURL: initialApplicationURL,
            trashURLs: trashURLs,
            applicationLauncher: applicationLauncher,
            onDidTrash: onDidTrash
        )
        retainedControllers.append(controller)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    init(initialApplicationURL: URL?,
         trashURLs: @escaping ([URL], @escaping () -> Void) -> Void,
         applicationLauncher: any ExternalApplicationLaunching,
         onDidTrash: @escaping () -> Void) {
        self.trashURLs = trashURLs
        self.applicationLauncher = applicationLauncher
        self.onDidTrash = onDidTrash
        self.currentApplicationURL = initialApplicationURL

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = String(localized: "Uninstall Application", comment: "Smart App Uninstaller window title.")
        window.minSize = NSSize(width: 680, height: 420)
        super.init(window: window)
        window.delegate = self

        buildUI(in: window)
        window.center()
        loadInstalledApps(selecting: initialApplicationURL)
        if let initialApplicationURL {
            scanApplication(at: initialApplicationURL)
        } else {
            updateEmptyState()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func windowWillClose(_ notification: Notification) {
        scanTask?.cancel()
        discoveryTask?.cancel()
        Self.retainedControllers.removeAll { $0 === self }
    }

    // MARK: - UI construction

    private func buildUI(in window: NSWindow) {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)

        let pickerLabel = NSTextField(labelWithString: String(localized: "Application:", comment: "Label before the application picker in Smart App Uninstaller."))
        pickerLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)

        appPopup.target = self
        appPopup.action = #selector(appPopupChanged(_:))
        appPopup.setAccessibilityIdentifier("uninstaller-app-popup")
        appPopup.setAccessibilityLabel(String(localized: "Installed application picker", comment: "Accessibility label for the installed applications dropdown."))
        appPopup.setContentHuggingPriority(.defaultLow, for: .horizontal)

        chooseButton.title = String(localized: "Choose .app…", comment: "Button to browse for an application bundle to uninstall.")
        chooseButton.bezelStyle = .rounded
        chooseButton.target = self
        chooseButton.action = #selector(chooseApplication(_:))
        chooseButton.setAccessibilityIdentifier("uninstaller-choose-app")

        rescanButton.title = String(localized: "Rescan", comment: "Button to rescan application artifacts.")
        rescanButton.bezelStyle = .rounded
        rescanButton.target = self
        rescanButton.action = #selector(rescanCurrentApplication(_:))
        rescanButton.setAccessibilityIdentifier("uninstaller-rescan")

        progressIndicator.style = .spinning
        progressIndicator.controlSize = .small
        progressIndicator.isDisplayedWhenStopped = false

        let topBar = NSStackView(views: [pickerLabel, appPopup, chooseButton, rescanButton, progressIndicator])
        topBar.orientation = .horizontal
        topBar.alignment = .centerY
        topBar.spacing = 8

        appIconView.imageScaling = .scaleProportionallyUpOrDown
        appIconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            appIconView.widthAnchor.constraint(equalToConstant: 40),
            appIconView.heightAnchor.constraint(equalToConstant: 40)
        ])

        appNameLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 2)
        appNameLabel.lineBreakMode = .byTruncatingTail
        appMetaLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        appMetaLabel.textColor = .secondaryLabelColor
        appMetaLabel.lineBreakMode = .byTruncatingMiddle

        let metaStack = NSStackView(views: [appNameLabel, appMetaLabel])
        metaStack.orientation = .vertical
        metaStack.alignment = .leading
        metaStack.spacing = 2

        let headerRow = NSStackView(views: [appIconView, metaStack])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 10

        bannerContainer.orientation = .horizontal
        bannerContainer.alignment = .centerY
        bannerContainer.spacing = 10
        bannerContainer.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        bannerContainer.wantsLayer = true
        bannerContainer.layer?.cornerRadius = 6
        bannerContainer.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.14).cgColor
        bannerContainer.isHidden = true

        bannerLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        bannerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        quitAppButton.title = String(localized: "Quit Application", comment: "Button to politely quit a running application before uninstalling it.")
        quitAppButton.bezelStyle = .rounded
        quitAppButton.target = self
        quitAppButton.action = #selector(quitRunningApplication(_:))
        quitAppButton.setAccessibilityIdentifier("uninstaller-quit-app")

        bannerContainer.addArrangedSubview(bannerLabel)
        bannerContainer.addArrangedSubview(quitAppButton)

        let columns: [(String, String, CGFloat)] = [
            ("select", "", 28),
            ("category", String(localized: "Category", comment: "Column header for artifact category."), 145),
            ("path", String(localized: "Location", comment: "Column header for artifact path."), 300),
            ("reason", String(localized: "Match Reason", comment: "Column header explaining why an artifact matched."), 200),
            ("size", String(localized: "Size", comment: "Column header for artifact size."), 90)
        ]
        for (identifier, title, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.width = width
            column.minWidth = identifier == "select" ? 28 : 60
            if identifier == "select" { column.maxWidth = 32 }
            tableView.addTableColumn(column)
        }
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = true
        tableView.rowHeight = 22
        tableView.dataSource = self
        tableView.delegate = self
        tableView.setAccessibilityIdentifier("uninstaller-artifacts-table")
        tableView.setAccessibilityLabel(String(localized: "Application files and related data", comment: "Accessibility label for the Smart App Uninstaller artifacts table."))

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.borderType = .bezelBorder

        selectRecommendedButton.title = String(localized: "Select Recommended", comment: "Select default high-confidence uninstall artifacts.")
        selectRecommendedButton.bezelStyle = .rounded
        selectRecommendedButton.target = self
        selectRecommendedButton.action = #selector(selectRecommended(_:))

        selectAllButton.title = String(localized: "Select All", comment: "Select all items in the list.")
        selectAllButton.bezelStyle = .rounded
        selectAllButton.target = self
        selectAllButton.action = #selector(selectAllArtifacts(_:))

        selectNoneButton.title = String(localized: "Select None", comment: "Clear all checked items in the list.")
        selectNoneButton.bezelStyle = .rounded
        selectNoneButton.target = self
        selectNoneButton.action = #selector(selectNoArtifacts(_:))

        revealButton.title = String(localized: "Reveal in Finder", comment: "Reveal selected items in Finder.")
        revealButton.bezelStyle = .rounded
        revealButton.target = self
        revealButton.action = #selector(revealSelected(_:))

        let selectionRow = NSStackView(views: [selectRecommendedButton, selectAllButton, selectNoneButton, revealButton])
        selectionRow.orientation = .horizontal
        selectionRow.alignment = .centerY
        selectionRow.spacing = 8

        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusLabel.setAccessibilityLabel(String(localized: "Uninstaller selection summary", comment: "Accessibility label for the Smart App Uninstaller status summary."))

        trashButton.title = String(localized: "Move Selected to Trash…", comment: "Primary action button to move checked items to the Trash.")
        trashButton.bezelStyle = .rounded
        trashButton.keyEquivalent = "\r"
        trashButton.target = self
        trashButton.action = #selector(moveSelectedToTrash(_:))
        trashButton.setAccessibilityIdentifier("uninstaller-move-to-trash")

        let footerRow = NSStackView(views: [statusLabel, trashButton])
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.spacing = 10

        root.addArrangedSubview(topBar)
        root.addArrangedSubview(headerRow)
        root.addArrangedSubview(bannerContainer)
        root.addArrangedSubview(scrollView)
        root.addArrangedSubview(selectionRow)
        root.addArrangedSubview(footerRow)

        window.contentView = root
        for view in [topBar, headerRow, bannerContainer, scrollView, selectionRow, footerRow] {
            view.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -28).isActive = true
        }
        scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
    }

    // MARK: - Discovery & scanning

    private func loadInstalledApps(selecting initialURL: URL?) {
        discoveryTask?.cancel()
        discoveryTask = Task { [weak self] in
            let discovered = await Task.detached(priority: .userInitiated) {
                AppUninstaller.discoverInstalledApplications()
            }.value
            guard !Task.isCancelled, let self else { return }
            self.installedApps = discovered
            self.rebuildAppPopup(selecting: initialURL ?? self.currentApplicationURL)
        }
    }

    private func rebuildAppPopup(selecting targetURL: URL?) {
        appPopup.removeAllItems()
        let placeholder = NSMenuItem(
            title: String(localized: "Select an installed application…", comment: "Placeholder item in the Smart App Uninstaller dropdown."),
            action: nil,
            keyEquivalent: ""
        )
        placeholder.representedObject = nil
        appPopup.menu?.addItem(placeholder)

        let standardizedTarget = targetURL?.standardizedFileURL
        var selectedIndex = 0
        for (index, app) in installedApps.enumerated() {
            let sizeText = ByteCountFormatter.string(fromByteCount: Int64(clamping: app.bundleSizeBytes), countStyle: .file)
            let title = String.localizedStringWithFormat(
                String(localized: "%1$@ (%2$@)", comment: "Application name with bundle size in the uninstaller dropdown."),
                app.metadata.displayName, sizeText
            )
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = app.metadata.bundleURL
            let icon = NSWorkspace.shared.icon(forFile: app.metadata.bundleURL.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            appPopup.menu?.addItem(item)
            if app.metadata.bundleURL.standardizedFileURL == standardizedTarget {
                selectedIndex = index + 1
            }
        }
        appPopup.selectItem(at: selectedIndex)
    }

    private func scanApplication(at url: URL) {
        scanTask?.cancel()
        currentApplicationURL = url
        currentPlan = nil
        selectedArtifactIDs = []
        tableView.reloadData()
        progressIndicator.startAnimation(nil)
        rescanButton.isEnabled = false
        trashButton.isEnabled = false
        bannerContainer.isHidden = true
        appIconView.image = NSWorkspace.shared.icon(forFile: url.path)
        appNameLabel.stringValue = url.deletingPathExtension().lastPathComponent
        appMetaLabel.stringValue = url.path
        statusLabel.stringValue = String(localized: "Scanning related files…", comment: "Status while scanning an application's related files.")

        scanTask = Task { [weak self] in
            let outcome: Result<AppUninstallPlan, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try AppUninstaller.scan(applicationAt: url))
                } catch {
                    return .failure(error)
                }
            }.value
            guard !Task.isCancelled, let self else { return }
            self.progressIndicator.stopAnimation(nil)
            self.rescanButton.isEnabled = true

            switch outcome {
            case .success(let plan):
                self.apply(plan: plan)
            case .failure(let error):
                self.applyScanError(error, for: url)
            }
        }
    }

    private func apply(plan: AppUninstallPlan) {
        currentPlan = plan
        selectedArtifactIDs = Set(plan.artifacts.filter(\.isSelectedByDefault).map(\.id))

        appIconView.image = NSWorkspace.shared.icon(forFile: plan.metadata.bundleURL.path)
        appNameLabel.stringValue = plan.metadata.displayName
        let bundleID = plan.metadata.bundleIdentifier ?? String(localized: "No bundle identifier", comment: "Fallback text when an application has no CFBundleIdentifier.")
        let totalText = ByteCountFormatter.string(fromByteCount: Int64(clamping: plan.totalBytes), countStyle: .file)
        if let version = plan.metadata.version, !version.isEmpty {
            appMetaLabel.stringValue = String.localizedStringWithFormat(
                String(localized: "%1$@ · v%2$@ · %3$@ total", comment: "Application metadata line with bundle ID, version, and total detected size."),
                bundleID, version, totalText
            )
        } else {
            appMetaLabel.stringValue = String.localizedStringWithFormat(
                String(localized: "%1$@ · %2$@ total", comment: "Application metadata line with bundle ID and total detected size."),
                bundleID, totalText
            )
        }

        if plan.isRunning {
            bannerContainer.isHidden = false
            bannerContainer.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.16).cgColor
            bannerLabel.textColor = .labelColor
            bannerLabel.stringValue = String(localized: "This application is currently running. Quit it before moving files to the Trash.", comment: "Warning banner when the target application is currently running.")
            quitAppButton.isHidden = false
        } else {
            bannerContainer.isHidden = true
        }

        tableView.reloadData()
        updateFooter()
    }

    private func applyScanError(_ error: Error, for url: URL) {
        currentPlan = nil
        selectedArtifactIDs = []
        tableView.reloadData()
        bannerContainer.isHidden = false
        bannerContainer.layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.14).cgColor
        bannerLabel.textColor = .labelColor
        quitAppButton.isHidden = true

        if let uninstallerError = error as? AppUninstallerError {
            switch uninstallerError {
            case .protectedSystemApplication:
                bannerLabel.stringValue = String(localized: "macOS system applications are protected and cannot be uninstalled.", comment: "Banner shown when a protected macOS system app is selected.")
            case .notAnApplicationBundle:
                bannerLabel.stringValue = String(localized: "The selected item is not a valid .app application bundle.", comment: "Banner shown when the selected path is not a valid .app bundle.")
            case .applicationDoesNotExist:
                bannerLabel.stringValue = String(localized: "The selected application no longer exists on disk.", comment: "Banner shown when an application bundle cannot be found.")
            case .protectedLocation:
                bannerLabel.stringValue = String(localized: "This location is protected and cannot be removed.", comment: "Banner shown when an item is in a protected system location.")
            }
        } else {
            bannerLabel.stringValue = error.localizedDescription
        }
        statusLabel.stringValue = url.path
        updateFooter()
    }

    private func updateEmptyState() {
        appIconView.image = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
        appNameLabel.stringValue = String(localized: "Choose an application to inspect", comment: "Header title before an application is chosen in Smart App Uninstaller.")
        appMetaLabel.stringValue = String(localized: "WS Commander scans the bundle, Library caches, preferences, containers, LaunchAgents, and installer receipts before moving checked items to the Trash.", comment: "Subtitle explaining what Smart App Uninstaller inspects.")
        bannerContainer.isHidden = true
        statusLabel.stringValue = String(localized: "No application selected.", comment: "Footer text when no application is selected.")
        updateFooter()
    }

    private func updateFooter() {
        guard let plan = currentPlan else {
            selectRecommendedButton.isEnabled = false
            selectAllButton.isEnabled = false
            selectNoneButton.isEnabled = false
            revealButton.isEnabled = false
            trashButton.isEnabled = false
            return
        }
        let hasArtifacts = !plan.artifacts.isEmpty
        selectRecommendedButton.isEnabled = hasArtifacts
        selectAllButton.isEnabled = hasArtifacts
        selectNoneButton.isEnabled = !selectedArtifactIDs.isEmpty
        revealButton.isEnabled = !selectedTableURLs().isEmpty || !selectedArtifactIDs.isEmpty

        let checkedArtifacts = plan.artifacts.filter { selectedArtifactIDs.contains($0.id) }
        let checkedBytes = checkedArtifacts.reduce(UInt64(0)) { $0 &+ $1.sizeBytes }
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(clamping: checkedBytes), countStyle: .file)

        if plan.inaccessibleLocations.isEmpty {
            statusLabel.stringValue = String.localizedStringWithFormat(
                String(localized: "Selected: %1$lld of %2$lld · %3$@", comment: "Uninstaller status showing checked count, total count, and reclaimable size."),
                Int64(checkedArtifacts.count), Int64(plan.artifacts.count), sizeText
            )
            statusLabel.toolTip = nil
        } else {
            statusLabel.stringValue = String.localizedStringWithFormat(
                String(localized: "Selected: %1$lld of %2$lld · %3$@ · %4$lld skipped (no permission)", comment: "Uninstaller status showing checked count, total count, size, and unreadable location count."),
                Int64(checkedArtifacts.count), Int64(plan.artifacts.count), sizeText, Int64(plan.inaccessibleLocations.count)
            )
            statusLabel.toolTip = plan.inaccessibleLocations.map(\.path).joined(separator: "\n")
        }
        trashButton.isEnabled = !checkedArtifacts.isEmpty
    }

    // MARK: - Actions

    @objc private func appPopupChanged(_ sender: Any?) {
        guard let url = appPopup.selectedItem?.representedObject as? URL else { return }
        scanApplication(at: url)
    }

    @objc private func chooseApplication(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Application to Uninstall", comment: "Open panel title for choosing an application bundle.")
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        rebuildAppPopup(selecting: url)
        scanApplication(at: url)
    }

    @objc private func rescanCurrentApplication(_ sender: Any?) {
        guard let url = currentApplicationURL else {
            loadInstalledApps(selecting: nil)
            return
        }
        scanApplication(at: url)
    }

    @objc private func quitRunningApplication(_ sender: Any?) {
        guard let plan = currentPlan else { return }
        for match in plan.runningProcesses {
            if let running = NSRunningApplication(processIdentifier: match.pid) {
                running.terminate()
            }
        }
        let targetURL = plan.metadata.bundleURL
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard let self else { return }
            self.scanApplication(at: targetURL)
        }
    }

    @objc private func selectRecommended(_ sender: Any?) {
        guard let plan = currentPlan else { return }
        selectedArtifactIDs = Set(plan.artifacts.filter(\.isSelectedByDefault).map(\.id))
        tableView.reloadData()
        updateFooter()
    }

    @objc private func selectAllArtifacts(_ sender: Any?) {
        guard let plan = currentPlan else { return }
        selectedArtifactIDs = Set(plan.artifacts.map(\.id))
        tableView.reloadData()
        updateFooter()
    }

    @objc private func selectNoArtifacts(_ sender: Any?) {
        selectedArtifactIDs = []
        tableView.reloadData()
        updateFooter()
    }

    @objc private func revealSelected(_ sender: Any?) {
        let urls = selectedTableURLs()
        if !urls.isEmpty {
            applicationLauncher.revealInFinder(urls)
            return
        }
        guard let plan = currentPlan else { return }
        let checked = plan.artifacts.filter { selectedArtifactIDs.contains($0.id) }.map(\.url)
        if !checked.isEmpty {
            applicationLauncher.revealInFinder(checked)
        }
    }

    @objc private func toggleArtifactCheckbox(_ sender: NSButton) {
        guard let plan = currentPlan, plan.artifacts.indices.contains(sender.tag) else { return }
        let id = plan.artifacts[sender.tag].id
        if sender.state == .on {
            selectedArtifactIDs.insert(id)
        } else {
            selectedArtifactIDs.remove(id)
        }
        updateFooter()
    }

    @objc private func moveSelectedToTrash(_ sender: Any?) {
        guard let plan = currentPlan, let window else { return }
        let filtered = AppUninstaller.filterTrashableURLs(from: plan.artifacts, selectedIDs: selectedArtifactIDs)
        guard !filtered.trashable.isEmpty else {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = String(localized: "Nothing Eligible to Trash", comment: "Alert title when selected uninstall items are all protected or empty.")
            alert.informativeText = String(localized: "All selected items are protected system locations and were skipped.", comment: "Alert message explaining why no items could be moved to the Trash.")
            alert.addButton(withTitle: String(localized: "OK", comment: "Dismiss alert."))
            alert.beginSheetModal(for: window)
            return
        }

        let checkedArtifacts = plan.artifacts.filter { selectedArtifactIDs.contains($0.id) }
        let sizeText = ByteCountFormatter.string(
            fromByteCount: Int64(clamping: checkedArtifacts.reduce(UInt64(0)) { $0 &+ $1.sizeBytes }),
            countStyle: .file
        )
        let confirmation = NSAlert()
        confirmation.alertStyle = .warning
        confirmation.messageText = String.localizedStringWithFormat(
            String(localized: "Move %1$lld items for %2$@ (%3$@) to the Trash?", comment: "Confirmation title before moving uninstalled application files to the Trash."),
            Int64(filtered.trashable.count), plan.metadata.displayName, sizeText
        )
        if plan.isRunning {
            confirmation.informativeText = String(localized: "The application is still running. Moving files while it runs may cause instability. Items are queued via WS Commander Operations and can be restored from the Trash until emptied.", comment: "Confirmation details when uninstalling a still-running app.")
        } else {
            confirmation.informativeText = String(localized: "Checked items will be moved to the Trash through WS Commander Operations and can be restored until the Trash is emptied.", comment: "Confirmation details before moving checked app files to the Trash.")
        }
        let moveButton = confirmation.addButton(withTitle: String(localized: "Move to Trash", comment: "Confirm moving checked files to the Trash."))
        moveButton.setAccessibilityIdentifier("uninstaller-trash-confirm")
        confirmation.addButton(withTitle: String(localized: "Cancel", comment: "Cancel moving files to the Trash."))

        let appURL = plan.metadata.bundleURL
        let trashingBundle = filtered.trashable.contains { $0.standardizedFileURL == appURL.standardizedFileURL }
        confirmation.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            self.trashURLs(filtered.trashable) { [weak self] in
                guard let self else { return }
                self.onDidTrash()
                if trashingBundle && !FileManager.default.fileExists(atPath: appURL.path) {
                    self.currentApplicationURL = nil
                    self.currentPlan = nil
                    self.selectedArtifactIDs = []
                    self.tableView.reloadData()
                    self.loadInstalledApps(selecting: nil)
                    self.updateEmptyState()
                    self.statusLabel.stringValue = String.localizedStringWithFormat(
                        String(localized: "Moved %1$@ files to the Trash.", comment: "Status message after moving an application's files to the Trash."),
                        plan.metadata.displayName
                    )
                } else {
                    self.scanApplication(at: appURL)
                }
            }
        }
    }

    private func selectedTableURLs() -> [URL] {
        guard let plan = currentPlan else { return [] }
        return tableView.selectedRowIndexes.compactMap { row in
            plan.artifacts.indices.contains(row) ? plan.artifacts[row].url : nil
        }
    }

    // MARK: - NSTableViewDataSource / NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        currentPlan?.artifacts.count ?? 0
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateFooter()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let plan = currentPlan, plan.artifacts.indices.contains(row),
              let identifier = tableColumn?.identifier.rawValue else { return nil }
        let artifact = plan.artifacts[row]

        if identifier == "select" {
            let checkbox = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleArtifactCheckbox(_:)))
            checkbox.state = selectedArtifactIDs.contains(artifact.id) ? .on : .off
            checkbox.tag = row
            checkbox.setAccessibilityLabel(artifact.url.lastPathComponent)
            return checkbox
        }

        let text: String
        switch identifier {
        case "category":
            text = Self.localizedCategoryName(artifact.category)
        case "path":
            text = Self.abbreviatedPath(artifact.url.path)
        case "reason":
            if artifact.requiresElevation {
                text = String.localizedStringWithFormat(
                    String(localized: "%1$@ (admin/system)", comment: "Artifact match reason suffix when a file lives in a shared system path."),
                    artifact.matchReason
                )
            } else {
                text = artifact.matchReason
            }
        case "size":
            text = ByteCountFormatter.string(fromByteCount: Int64(clamping: artifact.sizeBytes), countStyle: .file)
        default:
            text = ""
        }

        let label = NSTextField(labelWithString: text)
        label.lineBreakMode = identifier == "path" ? .byTruncatingMiddle : .byTruncatingTail
        label.toolTip = identifier == "path" ? artifact.url.path : text
        if identifier == "size" {
            label.alignment = .right
            label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        } else if artifact.category == .applicationBundle && identifier == "category" {
            label.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        }
        return label
    }

    private static func abbreviatedPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    private static func localizedCategoryName(_ category: AppArtifactCategory) -> String {
        switch category {
        case .applicationBundle: return String(localized: "Application Bundle", comment: "Artifact category for the .app bundle itself.")
        case .applicationSupport: return String(localized: "Application Support", comment: "Artifact category for Application Support data.")
        case .caches: return String(localized: "Caches", comment: "Artifact category for application caches.")
        case .preferences: return String(localized: "Preferences", comment: "Artifact category for preference plist files.")
        case .containers: return String(localized: "Sandbox Container", comment: "Artifact category for macOS app sandbox containers.")
        case .groupContainers: return String(localized: "Group Container", comment: "Artifact category for shared app group containers.")
        case .logs: return String(localized: "Logs", comment: "Artifact category for application log files.")
        case .launchAgents: return String(localized: "Launch Agent", comment: "Artifact category for LaunchAgents plist files.")
        case .launchDaemons: return String(localized: "Launch Daemon", comment: "Artifact category for LaunchDaemons plist files.")
        case .savedState: return String(localized: "Saved State", comment: "Artifact category for Saved Application State.")
        case .httpStorage: return String(localized: "HTTP Storage", comment: "Artifact category for HTTPStorages data.")
        case .webKit: return String(localized: "WebKit Data", comment: "Artifact category for WebKit cache/data.")
        case .applicationScripts: return String(localized: "Application Scripts", comment: "Artifact category for Application Scripts.")
        case .pkgReceiptFiles: return String(localized: "Installer Receipt", comment: "Artifact category for installer .pkg receipt files.")
        case .other: return String(localized: "Other", comment: "Fallback artifact category.")
        }
    }
}
