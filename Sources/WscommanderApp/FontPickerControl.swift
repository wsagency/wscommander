import AppKit

/// Compact button that opens a searchable popover listing system and installed font families rendered in their own typefaces.
@MainActor
final class FontPickerControl: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSTextFieldDelegate {
    private static let systemIdentifier = "system"

    private let button = NSButton(title: "", target: nil, action: nil)
    private let popover = NSPopover()
    private let searchField = NSSearchField()
    private let tableView = NSTableView()
    private var allFamilies: [String] = []
    private var filteredFamilies: [String] = []
    private var cachedSampleFonts: [String: NSFont] = [:]
    private var baseAccessibilityLabel = String(localized: "Font family", comment: "Default accessibility label for the visual font picker button.")

    var onChange: ((String) -> Void)?

    var stringValue: String = systemIdentifier {
        didSet {
            let trimmed = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = trimmed.isEmpty ? Self.systemIdentifier : trimmed
            if stringValue != normalized {
                stringValue = normalized
                return
            }
            updateButtonAppearance()
        }
    }

    var isEnabled: Bool {
        get { button.isEnabled }
        set { button.isEnabled = newValue }
    }

    var focusableControls: [NSView] {
        (button.isEnabled && button.acceptsFirstResponder) ? [button] : []
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setupButton()
        setupPopover()
        updateButtonAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func setControlAccessibility(identifier: String, label: String) {
        setAccessibilityIdentifier(identifier)
        baseAccessibilityLabel = label
        button.setAccessibilityIdentifier("\(identifier)-button")
        updateButtonAppearance()
    }

    private func setupButton() {
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.alignment = .left
        button.lineBreakMode = .byTruncatingTail
        button.image = NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)
        button.imagePosition = .imageTrailing
        button.target = self
        button.action = #selector(togglePopover(_:))
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: leadingAnchor),
            button.trailingAnchor.constraint(equalTo: trailingAnchor),
            button.topAnchor.constraint(equalTo: topAnchor),
            button.bottomAnchor.constraint(equalTo: bottomAnchor),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 210)
        ])
    }

    private func setupPopover() {
        let contentController = NSViewController()
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 290, height: 320))

        searchField.placeholderString = String(localized: "Filter fonts…", comment: "Placeholder in visual font picker search box.")
        searchField.setAccessibilityLabel(String(localized: "Filter fonts", comment: "Accessibility label for visual font picker search box."))
        searchField.setAccessibilityIdentifier("font-picker-search")
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("font-family"))
        column.title = String(localized: "Font", comment: "Font picker table column heading.")
        column.width = 258
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 26
        tableView.target = self
        tableView.action = #selector(tableClicked(_:))
        tableView.setAccessibilityLabel(String(localized: "Available fonts", comment: "Accessibility label for font picker list."))
        tableView.setAccessibilityIdentifier("font-picker-list")

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(searchField)
        root.addSubview(scrollView)
        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            searchField.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10)
        ])

        contentController.view = root
        popover.contentViewController = contentController
        popover.contentSize = NSSize(width: 290, height: 320)
        popover.behavior = .transient
    }

    private func reloadFamilies(matching query: String) {
        if allFamilies.isEmpty {
            let installed = NSFontManager.shared.availableFontFamilies.sorted {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
            allFamilies = [Self.systemIdentifier] + installed
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            filteredFamilies = allFamilies
        } else {
            let systemTitle = String(localized: "System Default", comment: "System default font option label.")
            filteredFamilies = allFamilies.filter { family in
                if family == Self.systemIdentifier {
                    return systemTitle.localizedCaseInsensitiveContains(trimmed)
                        || Self.systemIdentifier.localizedCaseInsensitiveContains(trimmed)
                }
                return family.localizedCaseInsensitiveContains(trimmed)
            }
        }
        tableView.reloadData()
        if let selectedIndex = filteredFamilies.firstIndex(of: stringValue) {
            tableView.selectRowIndexes(IndexSet(integer: selectedIndex), byExtendingSelection: false)
            tableView.scrollRowToVisible(selectedIndex)
        } else if !filteredFamilies.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
    }

    private func displayName(for identifier: String) -> String {
        identifier == Self.systemIdentifier
            ? String(localized: "System Default", comment: "System default font option label.")
            : identifier
    }

    private func sampleFont(for identifier: String) -> NSFont {
        if let cached = cachedSampleFonts[identifier] {
            return cached
        }
        let resolved: NSFont
        if identifier == Self.systemIdentifier {
            resolved = .systemFont(ofSize: 13)
        } else if let direct = NSFont(name: identifier, size: 13) {
            resolved = direct
        } else {
            resolved = NSFontManager.shared.font(withFamily: identifier, traits: [], weight: 5, size: 13)
                ?? .systemFont(ofSize: 13)
        }
        cachedSampleFonts[identifier] = resolved
        return resolved
    }

    private func updateButtonAppearance() {
        let title = displayName(for: stringValue)
        let font = sampleFont(for: stringValue)
        let attributed = NSAttributedString(string: title, attributes: [.font: font])
        button.attributedTitle = attributed
        button.setAccessibilityLabel(String.localizedStringWithFormat(
            String(localized: "%1$@: %2$@"), baseAccessibilityLabel, title
        ))
        button.setAccessibilityValue(title)
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard isEnabled else { return }
        if popover.isShown {
            popover.performClose(sender)
            return
        }
        searchField.stringValue = ""
        reloadFamilies(matching: "")
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        popover.contentViewController?.view.window?.makeFirstResponder(searchField)
    }

    @objc private func tableClicked(_ sender: Any?) {
        let row = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
        commitRow(row)
    }

    private func commitRow(_ row: Int) {
        guard filteredFamilies.indices.contains(row) else { return }
        let chosen = filteredFamilies[row]
        stringValue = chosen
        popover.performClose(nil)
        onChange?(chosen)
    }

    func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSSearchField === searchField {
            reloadFamilies(matching: searchField.stringValue)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === searchField else { return false }
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            guard !filteredFamilies.isEmpty else { return true }
            let next = min(filteredFamilies.count - 1, max(0, tableView.selectedRow + 1))
            tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
            tableView.scrollRowToVisible(next)
            return true
        case #selector(NSResponder.moveUp(_:)):
            guard !filteredFamilies.isEmpty else { return true }
            let previous = max(0, tableView.selectedRow - 1)
            tableView.selectRowIndexes(IndexSet(integer: previous), byExtendingSelection: false)
            tableView.scrollRowToVisible(previous)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            commitRow(tableView.selectedRow)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            popover.performClose(nil)
            return true
        default:
            return false
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        filteredFamilies.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard filteredFamilies.indices.contains(row) else { return nil }
        let family = filteredFamilies[row]
        let cellID = NSUserInterfaceItemIdentifier("FontPickerRowCell")
        let cell: NSTableCellView
        let checkView: NSImageView
        let label: NSTextField
        if let reused = tableView.makeView(withIdentifier: cellID, owner: self) as? NSTableCellView,
           let stack = reused.subviews.first as? NSStackView,
           stack.arrangedSubviews.count >= 2,
           let reusedCheck = stack.arrangedSubviews[0] as? NSImageView,
           let reusedLabel = stack.arrangedSubviews[1] as? NSTextField {
            cell = reused
            checkView = reusedCheck
            label = reusedLabel
        } else {
            cell = NSTableCellView()
            cell.identifier = cellID
            checkView = NSImageView()
            checkView.imageScaling = .scaleProportionallyDown
            checkView.translatesAutoresizingMaskIntoConstraints = false
            label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            let stack = NSStackView(views: [checkView, label])
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.spacing = 6
            stack.translatesAutoresizingMaskIntoConstraints = false
            cell.textField = label
            cell.addSubview(stack)
            NSLayoutConstraint.activate([
                checkView.widthAnchor.constraint(equalToConstant: 12),
                checkView.heightAnchor.constraint(equalToConstant: 12),
                stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        checkView.image = family == stringValue
            ? NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
            : nil
        label.font = sampleFont(for: family)
        label.stringValue = displayName(for: family)
        return cell
    }
}

/// Synchronized continuous slider, editable numeric field, and stepper for font point size selection.
@MainActor
final class FontSizeControl: NSView, NSTextFieldDelegate {
    private let slider = NSSlider(value: 12, minValue: 8, maxValue: 32, target: nil, action: nil)
    private let textField = NSTextField(frame: .zero)
    private let unitLabel = NSTextField(labelWithString: String(localized: "pt", comment: "Font size unit abbreviation (points)."))
    private let stepper = NSStepper()
    private let minValue: Double
    private let maxValue: Double
    private var displayedText = "12"

    var onChange: ((Double) -> Void)?

    var doubleValue: Double = 12 {
        didSet {
            let clamped = min(maxValue, max(minValue, doubleValue.isFinite ? doubleValue : minValue))
            if doubleValue != clamped {
                doubleValue = clamped
                return
            }
            syncSubcontrols()
        }
    }

    var textControl: NSTextField { textField }

    var isEnabled: Bool {
        get { slider.isEnabled }
        set {
            slider.isEnabled = newValue
            textField.isEnabled = newValue
            stepper.isEnabled = newValue
        }
    }

    var focusableControls: [NSView] {
        [slider, textField, stepper].filter { $0.isEnabled && $0.acceptsFirstResponder }
    }

    init(value: Double = 12, min: Double = 8, max: Double = 32) {
        self.minValue = min
        self.maxValue = max
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setupControls()
        self.doubleValue = Swift.min(max, Swift.max(min, value))
        syncSubcontrols()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func setControlAccessibility(identifier: String, label: String) {
        setAccessibilityIdentifier("\(identifier)-group")
        slider.setAccessibilityIdentifier("\(identifier)-slider")
        slider.setAccessibilityLabel(label)
        textField.setAccessibilityIdentifier(identifier)
        textField.setAccessibilityLabel(String(localized: "\(label) numeric value", comment: "Accessibility label for font size numeric field."))
        stepper.setAccessibilityIdentifier("\(identifier)-stepper")
        stepper.setAccessibilityLabel(String(localized: "Step \(label)", comment: "Accessibility label for font size stepper."))
    }

    func resolvedValue() -> Double? {
        let raw = textField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw == displayedText {
            return doubleValue
        }
        guard let parsed = try? Double(raw, format: .number, lenient: false),
              (minValue...maxValue).contains(parsed)
        else {
            return nil
        }
        doubleValue = parsed
        return parsed
    }

    private func setupControls() {
        slider.minValue = minValue
        slider.maxValue = maxValue
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(sliderChanged(_:))

        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimum = NSNumber(value: minValue)
        formatter.maximum = NSNumber(value: maxValue)
        formatter.maximumFractionDigits = 3
        textField.formatter = formatter
        textField.alignment = .right
        textField.delegate = self
        textField.target = self
        textField.action = #selector(fieldCommitted(_:))
        textField.translatesAutoresizingMaskIntoConstraints = false

        stepper.minValue = minValue
        stepper.maxValue = maxValue
        stepper.increment = 1
        stepper.valueWraps = false
        stepper.target = self
        stepper.action = #selector(stepperChanged(_:))

        unitLabel.textColor = .secondaryLabelColor
        unitLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        let stack = NSStackView(views: [slider, textField, unitLabel, stepper])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            slider.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            textField.widthAnchor.constraint(equalToConstant: 56),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private func syncSubcontrols() {
        slider.doubleValue = doubleValue
        stepper.doubleValue = doubleValue
        let formatted = doubleValue.formatted(.number.precision(.fractionLength(0...3)))
        displayedText = formatted
        if textField.currentEditor() == nil {
            textField.stringValue = formatted
        }
    }

    private func applyNewValue(_ raw: Double) {
        let clamped = min(maxValue, max(minValue, raw))
        guard clamped != doubleValue else { return }
        doubleValue = clamped
        onChange?(clamped)
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        let snapped = (sender.doubleValue * 2).rounded() / 2
        applyNewValue(snapped)
    }

    @objc private func stepperChanged(_ sender: NSStepper) {
        applyNewValue(sender.doubleValue)
    }

    @objc private func fieldCommitted(_ sender: NSTextField) {
        applyNewValue(sender.doubleValue)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if obj.object as? NSTextField === textField {
            applyNewValue(textField.doubleValue)
        }
    }
}
