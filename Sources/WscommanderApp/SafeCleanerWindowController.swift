import AppKit
import WscommanderCore

@MainActor
final class SafeCleanerWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private static var activeController: SafeCleanerWindowController?

    private let trashURLs: ([URL], @escaping () -> Void) -> Void
    private let applicationLauncher: any ExternalApplicationLaunching
    private let onDidTrash: () -> Void
    private let whitelistStore = CleanerWhitelistStore()

    private var activeSection: CleanerSection = .caches
    private var projectDirectory: URL
    private var minimumInstallerAgeDays: Int = 0
    private var whitelist: CleanerWhitelist

    private var currentResult: CleanerScanResult?
    private var selectedItemIDs: Set<String> = []
    private var scanTask: Task<Void, Never>?

    private let sectionSegmentedControl = NSSegmentedControl()
    private let rescanButton = NSButton()
    private let progressIndicator = NSProgressIndicator()

    private let contextLabel = NSTextField(labelWithString: "")
    private let chooseFolderButton = NSButton()
    private let ageFilterPopup = NSPopUpButton(frame: .zero, pullsDown: false)

    private let tableView = NSTableView()

    private let selectSafeButton = NSButton()
    private let selectAllButton = NSButton()
    private let selectNoneButton = NSButton()
    private let whitelistAddButton = NSButton()
    private let manageWhitelistButton = NSButton()
    private let revealButton = NSButton()

    private let statusLabel = NSTextField(labelWithString: "")
    private let externalToolLabel = NSTextField(labelWithString: "")
    private let trashButton = NSButton()

    static func open(initialProjectDirectory: URL,
                     trashURLs: @escaping ([URL], @escaping () -> Void) -> Void,
                     applicationLauncher: any ExternalApplicationLaunching,
                     onDidTrash: @escaping () -> Void) {
        if let existing = activeController {
            existing.updateProjectDirectoryIfNeeded(initialProjectDirectory)
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        let controller = SafeCleanerWindowController(
            initialProjectDirectory: initialProjectDirectory,
            trashURLs: trashURLs,
            applicationLauncher: applicationLauncher,
            onDidTrash: onDidTrash
        )
        activeController = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    init(initialProjectDirectory: URL,
         trashURLs: @escaping ([URL], @escaping () -> Void) -> Void,
         applicationLauncher: any ExternalApplicationLaunching,
         onDidTrash: @escaping () -> Void) {
        self.projectDirectory = initialProjectDirectory
        self.trashURLs = trashURLs
        self.applicationLauncher = applicationLauncher
        self.onDidTrash = onDidTrash
        self.whitelist = whitelistStore.load()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 590),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = String(localized: "Safe Cleaner & Project Purge", comment: "Safe Cleaner window title.")
        window.minSize = NSSize(width: 740, height: 450)
        super.init(window: window)
        window.delegate = self

        buildUI(in: window)
        window.center()
        updateContextControls()
        startScan()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func windowWillClose(_ notification: Notification) {
        scanTask?.cancel()
        if Self.activeController === self {
            Self.activeController = nil
        }
    }

    private func updateProjectDirectoryIfNeeded(_ directory: URL) {
        guard projectDirectory.standardizedFileURL != directory.standardizedFileURL else { return }
        projectDirectory = directory
        if activeSection == .projectArtifacts {
            updateContextControls()
            startScan()
        }
    }

    // MARK: - UI construction

    private func buildUI(in window: NSWindow) {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)

        sectionSegmentedControl.segmentCount = 3
        sectionSegmentedControl.setLabel(String(localized: "System & Dev Caches", comment: "Safe Cleaner tab for system and developer caches."), forSegment: 0)
        sectionSegmentedControl.setLabel(String(localized: "Project Artifacts", comment: "Safe Cleaner tab for build/dependency project folders."), forSegment: 1)
        sectionSegmentedControl.setLabel(String(localized: "Old Installers", comment: "Safe Cleaner tab for old .dmg/.pkg/.xip/.iso files."), forSegment: 2)
        sectionSegmentedControl.selectedSegment = 0
        sectionSegmentedControl.target = self
        sectionSegmentedControl.action = #selector(sectionChanged(_:))
        sectionSegmentedControl.setAccessibilityIdentifier("cleaner-section-tabs")
        sectionSegmentedControl.setAccessibilityLabel(String(localized: "Cleaner sections", comment: "Accessibility label for the Safe Cleaner section tabs."))

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        rescanButton.title = String(localized: "Rescan", comment: "Button to rescan cleaner items.")
        rescanButton.bezelStyle = .rounded
        rescanButton.target = self
        rescanButton.action = #selector(rescan(_:))
        rescanButton.setAccessibilityIdentifier("cleaner-rescan")

        progressIndicator.style = .spinning
        progressIndicator.controlSize = .small
        progressIndicator.isDisplayedWhenStopped = false

        let topBar = NSStackView(views: [sectionSegmentedControl, spacer, progressIndicator, rescanButton])
        topBar.orientation = .horizontal
        topBar.alignment = .centerY
        topBar.spacing = 8

        contextLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        contextLabel.textColor = .secondaryLabelColor
        contextLabel.lineBreakMode = .byTruncatingMiddle
        contextLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        chooseFolderButton.title = String(localized: "Choose Folder…", comment: "Button to select a root folder for project artifact scanning.")
        chooseFolderButton.bezelStyle = .rounded
        chooseFolderButton.target = self
        chooseFolderButton.action = #selector(chooseProjectFolder(_:))
        chooseFolderButton.setAccessibilityIdentifier("cleaner-choose-folder")

        ageFilterPopup.target = self
        ageFilterPopup.action = #selector(ageFilterChanged(_:))
        ageFilterPopup.setAccessibilityIdentifier("cleaner-age-filter")
        ageFilterPopup.setAccessibilityLabel(String(localized: "Installer minimum age filter", comment: "Accessibility label for the installer age dropdown."))
        let ageOptions: [(String, Int)] = [
            (String(localized: "All ages", comment: "Show installers of any age."), 0),
            (String(localized: "Older than 7 days", comment: "Show installers older than 7 days."), 7),
            (String(localized: "Older than 30 days", comment: "Show installers older than 30 days."), 30),
            (String(localized: "Older than 90 days", comment: "Show installers older than 90 days."), 90)
        ]
        for (title, days) in ageOptions {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.tag = days
            ageFilterPopup.menu?.addItem(item)
        }

        let contextBar = NSStackView(views: [contextLabel, chooseFolderButton, ageFilterPopup])
        contextBar.orientation = .horizontal
        contextBar.alignment = .centerY
        contextBar.spacing = 8

        let columns: [(String, String, CGFloat)] = [
            ("select", "", 28),
            ("name", String(localized: "Item", comment: "Safe Cleaner column header for item name."), 190),
            ("category", String(localized: "Category", comment: "Safe Cleaner column header for item category."), 150),
            ("path", String(localized: "Location", comment: "Safe Cleaner column header for item path."), 230),
            ("safety", String(localized: "Details", comment: "Safe Cleaner column header for safety level and details."), 165),
            ("size", String(localized: "Size", comment: "Safe Cleaner column header for item size."), 85)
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
        tableView.setAccessibilityIdentifier("cleaner-items-table")
        tableView.setAccessibilityLabel(String(localized: "Cleanable items", comment: "Accessibility label for the Safe Cleaner results table."))

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.borderType = .bezelBorder

        selectSafeButton.title = String(localized: "Select Safe", comment: "Select only items marked safe to rebuild.")
        selectSafeButton.bezelStyle = .rounded
        selectSafeButton.target = self
        selectSafeButton.action = #selector(selectSafeItems(_:))

        selectAllButton.title = String(localized: "Select All", comment: "Select all items in the list.")
        selectAllButton.bezelStyle = .rounded
        selectAllButton.target = self
        selectAllButton.action = #selector(selectAllItems(_:))

        selectNoneButton.title = String(localized: "Select None", comment: "Clear all checked items in the list.")
        selectNoneButton.bezelStyle = .rounded
        selectNoneButton.target = self
        selectNoneButton.action = #selector(selectNoItems(_:))

        whitelistAddButton.title = String(localized: "Exclude (Whitelist)", comment: "Add checked or highlighted items to the cleaner whitelist.")
        whitelistAddButton.bezelStyle = .rounded
        whitelistAddButton.target = self
        whitelistAddButton.action = #selector(addSelectionToWhitelist(_:))

        manageWhitelistButton.title = String(localized: "Manage Whitelist…", comment: "View or clear whitelisted cleaner paths.")
        manageWhitelistButton.bezelStyle = .rounded
        manageWhitelistButton.target = self
        manageWhitelistButton.action = #selector(manageWhitelist(_:))

        revealButton.title = String(localized: "Reveal in Finder", comment: "Reveal selected items in Finder.")
        revealButton.bezelStyle = .rounded
        revealButton.target = self
        revealButton.action = #selector(revealSelected(_:))

        let actionRow = NSStackView(views: [selectSafeButton, selectAllButton, selectNoneButton, whitelistAddButton, manageWhitelistButton, revealButton])
        actionRow.orientation = .horizontal
        actionRow.alignment = .centerY
        actionRow.spacing = 8

        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusLabel.setAccessibilityLabel(String(localized: "Cleaner selection summary", comment: "Accessibility label for the Safe Cleaner selection summary."))

        externalToolLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        externalToolLabel.textColor = .tertiaryLabelColor
        if let mole = ExternalCleanerToolDetector.detectMole() {
            externalToolLabel.isHidden = false
            externalToolLabel.stringValue = String.localizedStringWithFormat(
                String(localized: "Optional external tool detected: %1$@", comment: "Subtle footer indicator when an optional external CLI tool such as Mole is installed."),
                mole.name
            )
            externalToolLabel.toolTip = mole.executableURL.path
        } else {
            externalToolLabel.isHidden = true
        }

        trashButton.title = String(localized: "Move Selected to Trash…", comment: "Primary action button to move checked items to the Trash.")
        trashButton.bezelStyle = .rounded
        trashButton.keyEquivalent = "\r"
        trashButton.target = self
        trashButton.action = #selector(moveSelectedToTrash(_:))
        trashButton.setAccessibilityIdentifier("cleaner-move-to-trash")

        let footerRow = NSStackView(views: [statusLabel, externalToolLabel, trashButton])
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.spacing = 10

        root.addArrangedSubview(topBar)
        root.addArrangedSubview(contextBar)
        root.addArrangedSubview(scrollView)
        root.addArrangedSubview(actionRow)
        root.addArrangedSubview(footerRow)

        window.contentView = root
        for view in [topBar, contextBar, scrollView, actionRow, footerRow] {
            view.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -28).isActive = true
        }
        scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
    }

    // MARK: - Scanning

    private func updateContextControls() {
        switch activeSection {
        case .caches:
            chooseFolderButton.isHidden = true
            ageFilterPopup.isHidden = true
            selectSafeButton.isHidden = false
            contextLabel.stringValue = String(localized: "Safe items rebuild automatically. Orphaned app leftovers are marked Review and unchecked by default.", comment: "Context description on the System & Dev Caches tab.")
        case .projectArtifacts:
            chooseFolderButton.isHidden = false
            ageFilterPopup.isHidden = true
            selectSafeButton.isHidden = true
            contextLabel.stringValue = String.localizedStringWithFormat(
                String(localized: "Project root: %1$@", comment: "Context description showing the scanned project root folder."),
                Self.abbreviatedPath(projectDirectory.path)
            )
        case .oldInstallers:
            chooseFolderButton.isHidden = true
            ageFilterPopup.isHidden = false
            selectSafeButton.isHidden = true
            contextLabel.stringValue = String(localized: "Scans Downloads, Desktop, and Documents for .dmg, .pkg, .xip, and .iso installers.", comment: "Context description on the Old Installers tab.")
        }
    }

    private func startScan() {
        scanTask?.cancel()
        currentResult = nil
        selectedItemIDs = []
        tableView.reloadData()
        progressIndicator.startAnimation(nil)
        rescanButton.isEnabled = false
        trashButton.isEnabled = false
        statusLabel.stringValue = String(localized: "Scanning…", comment: "Status while Safe Cleaner scans disk items.")

        let section = activeSection
        let rootDir = projectDirectory
        let ageDays = minimumInstallerAgeDays
        let currentWhitelist = whitelist

        scanTask = Task { [weak self] in
            let result: CleanerScanResult = await Task.detached(priority: .userInitiated) {
                switch section {
                case .caches:
                    return SafeCleaner.scanSystemAndDevCaches(whitelist: currentWhitelist)
                case .projectArtifacts:
                    return SafeCleaner.scanProjectArtifacts(in: rootDir, whitelist: currentWhitelist)
                case .oldInstallers:
                    return SafeCleaner.scanOldInstallers(minimumAgeDays: ageDays, whitelist: currentWhitelist)
                }
            }.value
            guard !Task.isCancelled, let self else { return }
            self.progressIndicator.stopAnimation(nil)
            self.rescanButton.isEnabled = true
            self.currentResult = result
            self.selectedItemIDs = Set(result.items.filter(\.isSelectedByDefault).map(\.id))
            self.tableView.reloadData()
            self.updateFooter()
        }
    }

    private func updateFooter() {
        manageWhitelistButton.isEnabled = true
        guard let result = currentResult else {
            selectSafeButton.isEnabled = false
            selectAllButton.isEnabled = false
            selectNoneButton.isEnabled = false
            whitelistAddButton.isEnabled = false
            revealButton.isEnabled = false
            trashButton.isEnabled = false
            return
        }

        let hasItems = !result.items.isEmpty
        selectSafeButton.isEnabled = result.items.contains { $0.safety == .safe }
        selectAllButton.isEnabled = hasItems
        selectNoneButton.isEnabled = !selectedItemIDs.isEmpty
        whitelistAddButton.isEnabled = !candidateActionURLs().isEmpty
        revealButton.isEnabled = !candidateActionURLs().isEmpty

        let checkedItems = result.items.filter { selectedItemIDs.contains($0.id) }
        let checkedBytes = checkedItems.reduce(UInt64(0)) { $0 &+ $1.sizeBytes }
        let checkedSizeText = ByteCountFormatter.string(fromByteCount: Int64(clamping: checkedBytes), countStyle: .file)
        let totalSizeText = ByteCountFormatter.string(fromByteCount: Int64(clamping: result.totalBytes), countStyle: .file)

        if result.items.isEmpty {
            if result.skippedWhitelistedCount > 0 {
                statusLabel.stringValue = String.localizedStringWithFormat(
                    String(localized: "Nothing found · %1$lld whitelisted skipped", comment: "Cleaner summary when scan is empty but whitelisted items exist."),
                    Int64(result.skippedWhitelistedCount)
                )
            } else {
                statusLabel.stringValue = String(localized: "Nothing found to clean in this section.", comment: "Cleaner summary when zero cleanable items are found.")
            }
        } else if result.skippedWhitelistedCount > 0 {
            statusLabel.stringValue = String.localizedStringWithFormat(
                String(localized: "Selected: %1$lld of %2$lld (%3$@ of %4$@) · %5$lld whitelisted", comment: "Cleaner summary with selected count, sizes, and whitelisted count."),
                Int64(checkedItems.count), Int64(result.items.count), checkedSizeText, totalSizeText, Int64(result.skippedWhitelistedCount)
            )
        } else {
            statusLabel.stringValue = String.localizedStringWithFormat(
                String(localized: "Selected: %1$lld of %2$lld (%3$@ of %4$@)", comment: "Cleaner summary with selected count and reclaimable size vs total."),
                Int64(checkedItems.count), Int64(result.items.count), checkedSizeText, totalSizeText
            )
        }
        statusLabel.toolTip = result.inaccessibleLocations.isEmpty ? nil : result.inaccessibleLocations.map(\.path).joined(separator: "\n")
        trashButton.isEnabled = !checkedItems.isEmpty
    }

    private func candidateActionURLs() -> [URL] {
        guard let result = currentResult else { return [] }
        let highlighted = tableView.selectedRowIndexes.compactMap { row in
            result.items.indices.contains(row) ? result.items[row].url : nil
        }
        if !highlighted.isEmpty { return highlighted }
        return result.items.filter { selectedItemIDs.contains($0.id) }.map(\.url)
    }

    // MARK: - Actions

    @objc private func sectionChanged(_ sender: Any?) {
        switch sectionSegmentedControl.selectedSegment {
        case 1: activeSection = .projectArtifacts
        case 2: activeSection = .oldInstallers
        default: activeSection = .caches
        }
        updateContextControls()
        startScan()
    }

    @objc private func rescan(_ sender: Any?) {
        whitelist = whitelistStore.load()
        startScan()
    }

    @objc private func chooseProjectFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Project Folder to Scan", comment: "Open panel title for choosing a project directory.")
        panel.directoryURL = projectDirectory
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        projectDirectory = url
        updateContextControls()
        startScan()
    }

    @objc private func ageFilterChanged(_ sender: Any?) {
        minimumInstallerAgeDays = ageFilterPopup.selectedItem?.tag ?? 0
        startScan()
    }

    @objc private func selectSafeItems(_ sender: Any?) {
        guard let result = currentResult else { return }
        selectedItemIDs = Set(result.items.filter { $0.safety == .safe }.map(\.id))
        tableView.reloadData()
        updateFooter()
    }

    @objc private func selectAllItems(_ sender: Any?) {
        guard let result = currentResult else { return }
        selectedItemIDs = Set(result.items.map(\.id))
        tableView.reloadData()
        updateFooter()
    }

    @objc private func selectNoItems(_ sender: Any?) {
        selectedItemIDs = []
        tableView.reloadData()
        updateFooter()
    }

    @objc private func revealSelected(_ sender: Any?) {
        let urls = candidateActionURLs()
        guard !urls.isEmpty else { return }
        applicationLauncher.revealInFinder(urls)
    }

    @objc private func addSelectionToWhitelist(_ sender: Any?) {
        let urls = candidateActionURLs()
        guard !urls.isEmpty else { return }
        for url in urls {
            whitelist.add(url)
        }
        do {
            try whitelistStore.save(whitelist)
            startScan()
        } catch {
            showError(error)
        }
    }

    @objc private func manageWhitelist(_ sender: Any?) {
        guard let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(localized: "Cleaner Whitelist", comment: "Dialog title for managing excluded cleaner paths.")
        if whitelist.paths.isEmpty {
            alert.informativeText = String(localized: "No paths are currently excluded. Highlight or check items and choose Exclude (Whitelist) to keep them protected during future scans.", comment: "Explanation shown when the cleaner whitelist is empty.")
            alert.addButton(withTitle: String(localized: "Close", comment: "Close the whitelist dialog."))
            alert.beginSheetModal(for: window)
        } else {
            let listText = whitelist.paths.map(Self.abbreviatedPath).joined(separator: "\n")
            alert.informativeText = String.localizedStringWithFormat(
                String(localized: "Excluded paths (saved across launches):\n\n%1$@", comment: "Body listing whitelisted cleaner paths."),
                listText
            )
            alert.addButton(withTitle: String(localized: "Close", comment: "Close the whitelist dialog."))
            alert.addButton(withTitle: String(localized: "Clear Whitelist", comment: "Remove all paths from the cleaner whitelist."))
            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertSecondButtonReturn, let self else { return }
                self.whitelist = CleanerWhitelist()
                do {
                    try self.whitelistStore.save(self.whitelist)
                    self.startScan()
                } catch {
                    self.showError(error)
                }
            }
        }
    }

    @objc private func toggleItemCheckbox(_ sender: NSButton) {
        guard let result = currentResult, result.items.indices.contains(sender.tag) else { return }
        let id = result.items[sender.tag].id
        if sender.state == .on {
            selectedItemIDs.insert(id)
        } else {
            selectedItemIDs.remove(id)
        }
        updateFooter()
    }

    @objc private func moveSelectedToTrash(_ sender: Any?) {
        guard let result = currentResult, let window else { return }
        let filtered = SafeCleaner.filterTrashableURLs(from: result.items, selectedIDs: selectedItemIDs, whitelist: whitelist)
        guard !filtered.trashable.isEmpty else {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = String(localized: "Nothing Eligible to Trash", comment: "Alert title when selected cleaner items are protected or whitelisted.")
            alert.informativeText = String(localized: "All selected items are protected or whitelisted and were skipped.", comment: "Alert message explaining why no cleaner items were moved to the Trash.")
            alert.addButton(withTitle: String(localized: "OK", comment: "Dismiss alert."))
            alert.beginSheetModal(for: window)
            return
        }

        let checkedItems = result.items.filter { selectedItemIDs.contains($0.id) }
        let sizeText = ByteCountFormatter.string(
            fromByteCount: Int64(clamping: checkedItems.reduce(UInt64(0)) { $0 &+ $1.sizeBytes }),
            countStyle: .file
        )
        let confirmation = NSAlert()
        confirmation.alertStyle = .warning
        confirmation.messageText = String.localizedStringWithFormat(
            String(localized: "Move %1$lld selected items (%2$@) to the Trash?", comment: "Confirmation title before moving cleaner items to the Trash."),
            Int64(filtered.trashable.count), sizeText
        )
        confirmation.informativeText = String(localized: "Items will be moved to the Trash via WS Commander Operations and can be restored until the Trash is emptied.", comment: "Confirmation details before moving cleaner items to the Trash.")
        let moveButton = confirmation.addButton(withTitle: String(localized: "Move to Trash", comment: "Confirm moving cleaner items to the Trash."))
        moveButton.setAccessibilityIdentifier("cleaner-trash-confirm")
        confirmation.addButton(withTitle: String(localized: "Cancel", comment: "Cancel moving cleaner items to the Trash."))

        confirmation.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            self.trashURLs(filtered.trashable) { [weak self] in
                guard let self else { return }
                self.onDidTrash()
                self.startScan()
            }
        }
    }

    private func showError(_ error: Error) {
        guard let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Operation Failed", comment: "Alert title when updating the cleaner whitelist fails.")
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: String(localized: "OK", comment: "Dismiss alert."))
        alert.beginSheetModal(for: window)
    }

    // MARK: - NSTableViewDataSource / NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        currentResult?.items.count ?? 0
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateFooter()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let result = currentResult, result.items.indices.contains(row),
              let identifier = tableColumn?.identifier.rawValue else { return nil }
        let item = result.items[row]

        if identifier == "select" {
            let checkbox = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleItemCheckbox(_:)))
            checkbox.state = selectedItemIDs.contains(item.id) ? .on : .off
            checkbox.tag = row
            checkbox.setAccessibilityLabel(item.displayName)
            return checkbox
        }

        let text: String
        switch identifier {
        case "name":
            text = item.displayName
        case "category":
            text = Self.localizedCategoryName(item.category)
        case "path":
            text = Self.abbreviatedPath(item.detailPath)
        case "safety":
            let badge = item.safety == .safe
                ? String(localized: "Safe", comment: "Safety badge for items rebuilt automatically.")
                : String(localized: "Review", comment: "Safety badge for items that deserve user review before trashing.")
            text = String.localizedStringWithFormat(
                String(localized: "%1$@ · %2$@", comment: "Cleaner safety badge followed by reason text."),
                badge, item.reason
            )
        case "size":
            text = ByteCountFormatter.string(fromByteCount: Int64(clamping: item.sizeBytes), countStyle: .file)
        default:
            text = ""
        }

        let label = NSTextField(labelWithString: text)
        label.lineBreakMode = identifier == "path" ? .byTruncatingMiddle : .byTruncatingTail
        label.toolTip = identifier == "path" ? item.url.path : text
        if identifier == "size" {
            label.alignment = .right
            label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        } else if identifier == "safety" && item.safety == .review {
            label.textColor = .systemOrange
        }
        return label
    }

    private static func abbreviatedPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    private static func localizedCategoryName(_ category: CleanerCategory) -> String {
        switch category {
        case .xcodeDerivedData: return String(localized: "Xcode DerivedData", comment: "Cleaner category for Xcode DerivedData.")
        case .xcodeArchives: return String(localized: "Xcode Archives", comment: "Cleaner category for Xcode Archives.")
        case .xcodeDeviceSupport: return String(localized: "Xcode Device Support", comment: "Cleaner category for Xcode Device Support.")
        case .homebrewCache: return String(localized: "Homebrew Cache", comment: "Cleaner category for Homebrew downloads cache.")
        case .npmCache: return String(localized: "npm Cache", comment: "Cleaner category for npm cache.")
        case .pnpmCache: return String(localized: "pnpm Store", comment: "Cleaner category for pnpm store cache.")
        case .yarnCache: return String(localized: "Yarn Cache", comment: "Cleaner category for Yarn cache.")
        case .cargoCache: return String(localized: "Cargo Cache", comment: "Cleaner category for Rust Cargo registry cache.")
        case .pythonCache: return String(localized: "Python Cache", comment: "Cleaner category for pip and uv caches.")
        case .cocoaPodsCache: return String(localized: "CocoaPods Cache", comment: "Cleaner category for CocoaPods cache.")
        case .gradleCache: return String(localized: "Gradle Cache", comment: "Cleaner category for Gradle cache.")
        case .swiftPMCache: return String(localized: "SwiftPM Cache", comment: "Cleaner category for Swift Package Manager cache.")
        case .userAppCaches: return String(localized: "Application Cache", comment: "Cleaner category for user Library application caches.")
        case .orphanedAppLeftovers: return String(localized: "Orphaned App Data", comment: "Cleaner category for leftover data from uninstalled applications.")
        case .projectArtifact: return String(localized: "Project Artifact", comment: "Cleaner category for build and dependency project directories.")
        case .oldInstaller: return String(localized: "Installer Image", comment: "Cleaner category for old .dmg, .pkg, .xip, and .iso installers.")
        }
    }
}
