import AppKit
import UniformTypeIdentifiers
import WscommanderCore

@MainActor
final class AnalyticsCoordinator {
    let store: AnalyticsStore
    private(set) var windowController: AnalyticsWindowController?
    private var last = Date()
    private var active: Bool
    private var timer: Timer?

    init(url: URL, settings: GeneralSettings, active: Bool) {
        store = AnalyticsStore(url: url, isEnabled: settings.analyticsEnabled, retention: settings.analyticsRetention)
        self.active = active
        store.record(.launches)
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkpoint()
                if self?.windowController?.window?.isVisible == true { self?.windowController?.refresh() }
            }
        }
        timer?.tolerance = 3
    }

    func checkpoint(active next: Bool? = nil) {
        let end = Date()
        store.recordRuntime(from: last, to: end, active: active)
        last = end
        if let next { active = next }
    }

    func configure(_ settings: GeneralSettings) {
        checkpoint()
        store.configure(enabled: settings.analyticsEnabled, retention: settings.analyticsRetention)
        windowController?.refresh()
    }

    func stop() {
        timer?.invalidate()
        checkpoint()
        do { try store.flush() }
        catch { ApplicationLog.record("Could not save local analytics.", level: .warnings) }
    }

    func show(parent: NSWindow, theme: WorkspaceTheme, dispatcher: CommandDispatcher) {
        checkpoint()
        if windowController == nil {
            windowController = AnalyticsWindowController(store: store, dispatcher: dispatcher)
            windowController?.beforeReset = { [weak self] in self?.checkpoint() }
            WindowCentering.center(windowController?.window, on: parent)
        }
        windowController?.apply(theme)
        windowController?.refresh()
        windowController?.showWindow(nil)
    }
}

private final class ComparisonBar: NSView {
    var fraction = 0.0
    override func draw(_ dirtyRect: NSRect) {
        let track = NSRect(x: 4, y: bounds.midY - 4, width: max(0, bounds.width - 8), height: 8)
        NSColor.separatorColor.setFill()
        NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4).fill()
        guard fraction > 0 else { return }
        var fill = track
        fill.size.width = max(2, track.width * fraction)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: fill, xRadius: 4, yRadius: 4).fill()
    }
}

@MainActor
final class AnalyticsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private struct Row {
        let label: String
        let value: String
        let fraction: Double?
        let heading: Bool
    }

    private let store: AnalyticsStore
    private let dispatcher: CommandDispatcher
    private let range = NSSegmentedControl(labels: [
        String(localized: "Today"), String(localized: "7 Days"), String(localized: "30 Days"), String(localized: "All Time")
    ], trackingMode: .selectOne, target: nil, action: nil)
    private let section = NSSegmentedControl(labels: [
        String(localized: "Transfers"), String(localized: "Application"), String(localized: "MCP & AI Agents")
    ], trackingMode: .selectOne, target: nil, action: nil)
    private let background = NSVisualEffectView()
    private let state = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private var cards: [NSTextField] = []
    private var rows: [Row] = []
    private var pendingReport: Task<Void, Never>?
    private var resetting = false
    private(set) var displayedRange: AnalyticsRange?
    private var displayedReport: AnalyticsReport?
    private var exportButtons: [NSButton] = []
    var beforeReset: (() -> Void)?

    init(store: AnalyticsStore, dispatcher: CommandDispatcher) {
        self.store = store
        self.dispatcher = dispatcher
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 610),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = String(localized: "Analytics")
        window.minSize = NSSize(width: 870, height: 480)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        build(window)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ theme: WorkspaceTheme) {
        window?.appearance = theme.appearanceName.flatMap { NSAppearance(named: $0) }
        background.material = theme.usesGlass ? .underWindowBackground : .windowBackground
        window?.titlebarSeparatorStyle = theme.usesGlass ? .none : .automatic
    }

    private func build(_ window: NSWindow) {
        window.contentView = background
        background.material = .windowBackground
        range.selectedSegment = 1
        section.selectedSegment = 0
        range.setAccessibilityLabel(String(localized: "Time range"))
        range.setAccessibilityIdentifier("analytics-range")
        section.setAccessibilityLabel(String(localized: "Analytics section"))
        section.setAccessibilityIdentifier("analytics-section")
        for control in [range, section] { control.target = self; control.action = #selector(changeSelection) }

        let header = NSStackView(views: [section, NSView(), range])
        let summary = NSStackView()
        summary.distribution = .fillEqually
        summary.spacing = 10
        for title in [String(localized: "Copied and moved"), String(localized: "Average MB/s"),
                      String(localized: "Peak MB/s"), String(localized: "Active time"), String(localized: "Agent calls")] {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 12, weight: .medium)
            let number = NSTextField(labelWithString: "")
            number.font = .monospacedDigitSystemFont(ofSize: 19, weight: .semibold)
            number.lineBreakMode = .byTruncatingTail
            let stack = NSStackView(views: [label, number])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 5
            stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
            let box = NSBox()
            box.boxType = .custom
            box.fillColor = .controlBackgroundColor
            box.borderColor = .separatorColor
            box.cornerRadius = 9
            box.contentViewMargins = .zero
            box.contentView = stack
            box.heightAnchor.constraint(equalToConstant: 72).isActive = true
            summary.addArrangedSubview(box)
            cards.append(number)
        }

        table.setAccessibilityLabel(String(localized: "Analytics details"))
        table.setAccessibilityIdentifier("analytics-details")
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 28
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        for (id, name, width) in [("metric", String(localized: "Metric"), 300.0),
                                  ("bar", String(localized: "Comparison"), 150.0),
                                  ("value", String(localized: "Value"), 345.0)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = name
            column.width = width
            column.minWidth = id == "value" ? 300 : 80
            table.addTableColumn(column)
        }
        table.delegate = self
        table.dataSource = self
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = table
        let json = NSButton(title: String(localized: "Export JSON…"), target: self, action: #selector(exportJSON))
        let csv = NSButton(title: String(localized: "Export CSV…"), target: self, action: #selector(exportCSV))
        exportButtons = [json, csv]
        let reset = NSButton(title: String(localized: "Reset Analytics Data"), target: self, action: #selector(resetData))
        reset.setAccessibilityIdentifier("analytics-reset")
        for button in [json, csv, reset] { button.setAccessibilityLabel(button.title) }
        state.font = .systemFont(ofSize: 12)
        state.lineBreakMode = .byTruncatingTail
        let footer = NSStackView(views: [state, NSView(), reset, csv, json])
        let body = NSStackView(views: [header, summary, scroll, footer])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 16
        body.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(body)
        for view in body.arrangedSubviews { view.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true }
        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: background.topAnchor, constant: 18),
            body.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -16),
            body.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 20),
            body.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -20)
        ])
        window.initialFirstResponder = section
        section.nextKeyView = range
        range.nextKeyView = table
        table.nextKeyView = reset
        reset.nextKeyView = csv
        csv.nextKeyView = json
        json.nextKeyView = section
    }

    private var selectedRange: AnalyticsRange { AnalyticsRange.allCases[range.selectedSegment] }
    private func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...2))) }
    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
    private func duration(_ value: Double) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        return formatter.string(from: value) ?? "—"
    }

    @objc private func changeSelection() {
        refresh()
    }

    func refresh() {
        pendingReport?.cancel()
        guard !resetting else { return }
        let requested = selectedRange
        let changedRange = displayedRange != requested
        displayedRange = nil
        displayedReport = nil
        for button in exportButtons { button.isEnabled = false }
        state.stringValue = store.isEnabled ? String(localized: "Local only · Settings › General") : String(localized: "Recording is off")
        pendingReport = Task { [weak self, store] in
            guard !Task.isCancelled else { return }
            let data = await store.reportAsync(requested)
            guard !Task.isCancelled, let self, requested == self.selectedRange else { return }
            self.displayedRange = requested
            self.displayedReport = data
            self.render(data)
            if changedRange && !self.rows.isEmpty { self.table.scrollRowToVisible(0) }
            for button in self.exportButtons { button.isEnabled = true }
        }
    }

    private func render(_ data: AnalyticsReport) {
        let copied = data.operations["copy"]?.bytes ?? 0
        let moved = data.operations["move"]?.bytes ?? 0
        let total = copied.addingReportingOverflow(moved)
        let values = [bytes(total.overflow ? .max : total.partialValue), number(data.throughput.average),
                      number(data.throughput.peak), duration(data.activeSeconds), data[.calls].formatted()]
        for (card, value) in zip(cards, values) { card.stringValue = value; card.toolTip = value }
        rows.removeAll(keepingCapacity: true)
        switch section.selectedSegment {
        case 0: transfers(data)
        case 1: application(data)
        default: agents(data)
        }
        table.reloadData()
    }

    private func row(_ label: String, _ value: String = "", bar: Double? = nil) {
        rows.append(.init(label: label, value: value, fraction: bar, heading: value.isEmpty))
    }

    private func transfers(_ data: AnalyticsReport) {
        let labels: [AnalyticsRoute: String] = [
            .clone: String(localized: "APFS clone"), .stream: String(localized: "Local stream"),
            .local: String(localized: "Local"), .external: String(localized: "External volume"),
            .smbRead: String(localized: "SMB → Local"), .smbWrite: String(localized: "Local → SMB"),
            .smbBoth: "SMB → SMB", .direct: String(localized: "Direct SMB Copy"),
            .sftpRead: String(localized: "SFTP → Local"), .sftpWrite: String(localized: "Local → SFTP"),
            .ftpRead: String(localized: "FTP → Local"), .ftpWrite: String(localized: "Local → FTP")
        ]
        let operations: [AnalyticsOperation: String] = [
            .copy: String(localized: "Copy"), .move: String(localized: "Move"), .trash: String(localized: "Trash"),
            .delete: String(localized: "Delete Permanently"), .pack: String(localized: "Pack"),
            .extract: String(localized: "Unpack"), .sync: String(localized: "Synchronize Directories")
        ]
        func comparison(_ title: String, _ values: [(String, AnalyticsVolume)]) {
            row(title, String(localized: "Data · Average / Median / Peak (MB/s)"))
            let maximum = values.map { $0.1.speed.average }.max() ?? 0
            for (name, value) in values {
                let speed = value.speed
                let rates = [speed.average, speed.percentile(0.5), speed.peak].map(number).joined(separator: " / ")
                row(name, bytes(value.bytes) + "  ·  " + (speed.count == 0 ? "—" : rates),
                    bar: maximum > 0 ? speed.average / maximum : 0)
            }
            if values.isEmpty { row(String(localized: "No activity in this period"), "—") }
        }
        comparison(String(localized: "Transfer routes"), AnalyticsRoute.allCases.compactMap { route in
            data.routes[route.rawValue].map { (labels[route]!, $0) }
        })
        comparison(String(localized: "Servers and volumes · private IDs"), data.endpoints.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
        row(String(localized: "Operations"), String(localized: "Items · Data"))
        for op in AnalyticsOperation.allCases {
            let value = data.operations[op.rawValue]
            row(operations[op]!, (value?.items ?? 0).formatted() + "  ·  " + bytes(value?.bytes ?? 0))
        }
        row(String(localized: "Queue"))
        row(String(localized: "Jobs"), data[.jobs].formatted())
        row(String(localized: "Average / maximum wait"), number(data.waitSeconds.average) + " / " + number(data.waitSeconds.peak) + " s")
        row(String(localized: "Overwrite / Skip / Rename"), counts(data, [.overwrite, .skip, .rename]))
        row(String(localized: "Cancellations / Errors"), counts(data, [.cancellations, .errors]))
        row(String(localized: "Checksum verifications"), data[.checksums].formatted())
    }

    private func counts(_ report: AnalyticsReport, _ keys: [AnalyticsCounter]) -> String {
        keys.map { report[$0].formatted() }.joined(separator: " / ")
    }

    private func ranked(_ values: [String: Int], title: (String) -> String) {
        let maximum = Double(max(1, values.values.max() ?? 0))
        for (key, value) in values.sorted(by: { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }) {
            row(title(key), value.formatted(), bar: Double(value) / maximum)
        }
    }

    private func application(_ data: AnalyticsReport) {
        row(String(localized: "Uptime"), duration(data.uptimeSeconds))
        row(String(localized: "Launches / Active days"), counts(data, [.launches, .activeDays]))
        row(String(localized: "Lister modes"))
        for (name, key) in [(String(localized: "Text"), AnalyticsCounter.text), (String(localized: "Hex"), .hex),
                            (String(localized: "Image"), .image), (String(localized: "Markdown"), .markdown)] {
            row(name, data[key].formatted())
        }
        row(String(localized: "Commands"))
        ranked(data.commands) { dispatcher.localizedTitle(for: CommandID($0)) ?? $0 }
    }

    private func client(_ name: String) -> String {
        switch AnalyticsClient(rawValue: name) {
        case .claudeCode: "Claude Code"
        case .claudeDesktop: "Claude Desktop"
        case .codex: "Codex"
        default: String(localized: "Other clients")
        }
    }

    private func agents(_ data: AnalyticsReport) {
        row(String(localized: "Read / View / Modify"), counts(data, [.read, .view, .mutating]))
        row(String(localized: "Trash / Permanent delete"), counts(data, [.trash, .delete]))
        row(String(localized: "Blocked commands / Protected locations"), counts(data, [.commandBlocks, .protectedBlocks]))
        row(String(localized: "Permission denials"), data[.permissionBlocks].formatted())
        row(String(localized: "Errors / Timeouts"), counts(data, [.toolErrors, .timeouts]))
        row(String(localized: "Tool latency (p50 / p95)"), number(data.latencyMS.percentile(0.5)) + " / " + number(data.latencyMS.percentile(0.95)) + " ms")
        row(String(localized: "Entries searched / inspected"), counts(data, [.searched, .inspected]))
        row(String(localized: "Copied / Moved / Archived"), [AnalyticsCounter.agentCopyBytes, .agentMoveBytes, .agentArchiveBytes]
            .map { bytes(Int64(data[$0])) }.joined(separator: " / "))
        row(String(localized: "Items trashed"), data[.agentTrashItems].formatted())
        row(String(localized: "Clients"))
        ranked(data.clients, title: client)
        row(String(localized: "Tools"))
        ranked(data.tools) { "mcp__ws-commander__" + $0 }
        row(String(localized: "Recent activity · last 50 calls"))
        let sessions = Dictionary(grouping: data.recent, by: \.session)
        for calls in sessions.values.sorted(by: { $0[0].time > $1[0].time }) {
            let latest = calls[0]
            row(client(latest.client.rawValue), latest.time.formatted(date: .abbreviated, time: .shortened) + "  ·  " +
                String(localized: "Agent calls") + " " + calls.count.formatted())
            for call in calls {
                row(call.tool, call.time.formatted(date: .omitted, time: .standard) + "  ·  " +
                    number(call.milliseconds) + " ms  ·  " + (call.outcome == .success ? String(localized: "Completed") : String(localized: "Failed")))
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row index: Int) -> NSView? {
        let item = rows[index]
        if column?.identifier.rawValue == "bar" {
            guard let fraction = item.fraction else { return nil }
            let bar = ComparisonBar()
            bar.fraction = fraction
            bar.setAccessibilityElement(false)
            return bar
        }
        let text = column?.identifier.rawValue == "metric" ? item.label : item.value
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 13, weight: item.heading ? .semibold : .regular)
        field.lineBreakMode = .byTruncatingTail
        field.toolTip = text
        return field
    }

    @objc private func resetData() {
        guard !resetting else { return }
        beforeReset?()
        resetting = true
        pendingReport?.cancel()
        displayedRange = nil
        displayedReport = nil
        for button in exportButtons { button.isEnabled = false }
        rows.removeAll()
        table.reloadData()
        for card in cards { card.stringValue = "—"; card.toolTip = nil }
        Task {
            do { try await store.resetAsync() }
            catch { NSApp.presentError(error) }
            resetting = false
            refresh()
        }
    }

    @objc private func exportJSON() { export(.json) }
    @objc private func exportCSV() { export(.commaSeparatedText) }

    private func export(_ type: UTType) {
        guard let window, let report = displayedReport else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = "WS Commander – " + String(localized: "Analytics")
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let data = type == .json ? try report.json() : report.csv()
                try data.write(to: url, options: .atomic)
            } catch { NSApp.presentError(error) }
        }
    }
}
