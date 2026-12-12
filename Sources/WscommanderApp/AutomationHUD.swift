import AppKit
import WscommanderCore

/// The controls stay reachable even with the toolbar, command line and function keys hidden.
@MainActor
final class AutomationHUD: NSObject {
    private weak var controller: AutomationController?
    let bar = NSStackView()
    let activity = NSButton()
    let pause = NSButton()
    let stop = NSButton()
    let popover = NSPopover()
    let inspector = AutomationInspector()
    private let title = String(localized: "Automation activity")

    init(controller: AutomationController) {
        self.controller = controller
        super.init()
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.edgeInsets = NSEdgeInsets(top: 3, left: 10, bottom: 3, right: 10)
        bar.spacing = 8
        bar.isHidden = true
        for (button, identifier, action) in [(activity, "activity", #selector(showActivity)),
                                             (pause, "pause", #selector(togglePause)),
                                             (stop, "stop", #selector(toggleSessions))] {
            button.target = self
            button.action = action
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.setAccessibilityIdentifier("automation-hud-" + identifier)
            bar.addArrangedSubview(button)
        }
        activity.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: title)
        activity.imagePosition = .imageLeading
        activity.alignment = .left
        activity.lineBreakMode = .byTruncatingMiddle
        activity.setContentHuggingPriority(.defaultLow, for: .horizontal)
        activity.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        activity.setAccessibilityHelp(String(localized: "Show running and recent automation calls"))
        activity.nextKeyView = pause
        pause.nextKeyView = stop
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = inspector
    }

    func refresh(clients: [String], recent: String?, active: [AutomationActiveRequest], entries: [AutomationAuditEntry]) {
        guard let controller else { return }
        let stopped = controller.sessionsStopped
        let paused = controller.writesPaused
        let visible = stopped || paused || !clients.isEmpty || recent != nil || !active.isEmpty
            || (popover.isShown && controller.isListening)
        if bar.isHidden == visible {
            bar.isHidden = !visible
            if !visible { popover.close() }
            bar.window?.recalculateKeyViewLoop()
        }
        guard visible else { return }
        var parts = [title]
        if stopped {
            parts.append(String(localized: "Stopped"))
        } else {
            if paused { parts.append(String(localized: "Writes paused")) }
            if let request = active.first {
                parts += [request.client, request.method.descriptor.tool ?? request.method.rawValue,
                          AutomationInspector.elapsed(request)]
            } else if let last = entries.last, Date().timeIntervalSince(last.date) < 15,
                      clients.contains(last.client), let tool = AutomationMethod.named(last.method)?.descriptor.tool {
                // Short calls may finish between samples. Show them as recent, never as still running.
                parts += [last.client, String(localized: "Recent"), tool, AutomationInspector.duration(last.durationMS)]
            } else if let client = clients.first {
                parts.append(client)
            } else if let recent {
                parts += [String(localized: "Recent"), recent]
            }
        }
        let label = parts.joined(separator: "  ·  ")
        if activity.title != label {
            activity.title = label
            activity.toolTip = label
            activity.setAccessibilityLabel(label)
        }
        let pauseTitle = paused ? String(localized: "Resume writes") : String(localized: "Pause writes")
        let stopTitle = stopped ? String(localized: "Restart automation") : String(localized: "Stop automation")
        if pause.title != pauseTitle {
            pause.title = pauseTitle
            pause.setAccessibilityLabel(pauseTitle)
            pause.toolTip = String(localized: "Reading and navigation remain available while writes are paused.")
        }
        if stop.title != stopTitle {
            stop.title = stopTitle
            stop.setAccessibilityLabel(stopTitle)
            stop.toolTip = stopped ? stopTitle : String(localized: "Disconnect all clients and close the socket until restart.")
        }
        if pause.isEnabled != controller.isListening { pause.isEnabled = controller.isListening }
        if popover.isShown { inspector.update(active: active, entries: entries) }
    }

    @objc private func togglePause() { controller?.togglePause() }
    @objc private func toggleSessions() { controller?.toggleSessions() }

    @objc private func showActivity() {
        if popover.isShown { popover.close(); return }
        popover.show(relativeTo: activity.bounds, of: activity, preferredEdge: .maxY)
        controller?.refreshActivity()
    }
}

/// Read the same bounded records that are appended to JSONL. The outcome describes
/// the RPC, which may have queued an operation that still needs a confirmation.
@MainActor
final class AutomationInspector: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private var active: [AutomationActiveRequest] = []
    private var entries: [AutomationAuditEntry] = []
    private let time = DateFormatter()

    override func loadView() {
        time.timeStyle = .medium
        let heading = NSTextField(labelWithString: String(localized: "Automation activity"))
        heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let note = NSTextField(wrappingLabelWithString: String(localized: "Results describe requests. Check Operations for the final file changes."))
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let columns: [(String, CGFloat)] = [
            (String(localized: "Time"), 82), (String(localized: "Client"), 90),
            (String(localized: "Tool"), 120), (String(localized: "Target"), 140),
            (String(localized: "Result"), 105), (String(localized: "Duration"), 78)
        ]
        for (index, item) in columns.enumerated() {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(index)))
            column.title = item.0
            column.width = item.1
            table.addTableColumn(column)
        }
        table.usesAlternatingRowBackgroundColors = true
        table.setAccessibilityLabel(String(localized: "Automation audit log"))
        table.setAccessibilityIdentifier("automation-hud-audit")
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = table
        let stack = NSStackView(views: [heading, note, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: 660),
            scroll.heightAnchor.constraint(equalToConstant: 234),
            note.widthAnchor.constraint(equalTo: scroll.widthAnchor)
        ])
        view = stack
        preferredContentSize = stack.fittingSize
        stack.setFrameSize(preferredContentSize)
        table.nextKeyView = table
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.initialFirstResponder = table
        view.window?.makeFirstResponder(table)
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        update(active: [], entries: [])
    }

    func update(active: [AutomationActiveRequest], entries: [AutomationAuditEntry]) {
        guard !active.isEmpty || !self.active.isEmpty || self.entries.first?.id != entries.last?.id else { return }
        self.active = active
        self.entries = Array(entries.suffix(100).reversed())
        table.reloadData()
    }

    static func elapsed(_ request: AutomationActiveRequest) -> String {
        request.started.duration(to: .now).formatted(.time(pattern: .minuteSecond))
    }

    static func duration(_ milliseconds: Int) -> String {
        Duration.milliseconds(milliseconds).formatted(.units(allowed: [.milliseconds], width: .abbreviated))
    }

    func numberOfRows(in tableView: NSTableView) -> Int { active.count + entries.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column, let index = Int(column.identifier.rawValue), row >= 0 else { return nil }
        let values: [String]
        if row < active.count {
            let call = active[row]
            values = ["—", call.client, call.method.descriptor.tool ?? call.method.rawValue, "—",
                      String(localized: "Running"), Self.elapsed(call)]
        } else {
            guard entries.indices.contains(row - active.count) else { return nil }
            let entry = entries[row - active.count]
            let tool = AutomationMethod.named(entry.method)?.descriptor.tool ?? entry.method
            let result: String
            switch entry.outcome {
            case "ok": result = String(localized: "Allowed")
            case "permissionDenied", "destructiveNotAllowed", "commandUnavailable", "denied":
                result = String(localized: "Blocked") + " · " + entry.outcome
            default: result = entry.outcome
            }
            values = [time.string(from: entry.date), entry.client, tool, entry.target, result,
                      Self.duration(entry.durationMS)]
        }
        let cell = table.makeView(withIdentifier: column.identifier, owner: self) as? NSTextField ?? NSTextField(labelWithString: "")
        cell.identifier = column.identifier
        cell.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        cell.lineBreakMode = .byTruncatingMiddle
        cell.stringValue = values[index]
        cell.toolTip = values[index]
        return cell
    }
}
