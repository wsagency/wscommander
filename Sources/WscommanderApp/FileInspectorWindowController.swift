import AppKit
import QuickLookUI
import WscommanderCore

@MainActor
final class FileInspectorWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private var url: URL
    private var orderedFileURLs: [URL]
    private var siblingIndex: Int
    private let inspector = LocalFileInspector()
    private let modeChoice = NSSegmentedControl(labels: ["Text", "Hex", "Image", "Preview"], trackingMode: .selectOne, target: nil, action: nil)
    private let prefixChoice = NSPopUpButton()
    private let fallbackChoice = NSPopUpButton()
    private let fileInfo = NSTextField(wrappingLabelWithString: "Reading a bounded file prefix…")
    private let textView = NSTextView()
    private let expectedHashField = NSTextField()
    private let computeButton = NSButton(title: "Compute SHA-256", target: nil, action: nil)
    private let verifyButton = NSButton(title: "Verify", target: nil, action: nil)
    private let digestStatus = NSTextField(wrappingLabelWithString: "SHA-256 has not been computed.")
    private let hashProgress = NSProgressIndicator()
    private let imageView = NSImageView()
    private var imageZoom: CGFloat = 1
    private let contentScroll = NSScrollView()
    private let quickLookView: QLPreviewView? = QLPreviewView(frame: .zero, style: .normal)
    private let hexTable = NSTableView()
    private var pagedReader: PagedFileReader?
    private var inspection: FileInspection?
    private var inspectionError: Error?
    private var inspectionTask: Task<Void, Never>?
    private var checksumTask: Task<ChecksumResult, Error>?
    private var verificationTask: Task<Bool, Error>?
    private var inspectionGeneration = UUID()
    private var checksumGeneration = UUID()
    private var checksumResult: ChecksumResult?
    private var fileSummary = ""
    private var currentOffset: UInt64 = 0
    private var wordWrap = true
    private var fontSize: CGFloat = 12
    private var searchText = ""
    private var caseSensitive = false
    private var hexSearch = false
    private var findTask: Task<Void, Never>?

    init(url: URL, orderedFileURLs: [URL] = []) {
        self.url = url.standardizedFileURL
        self.orderedFileURLs = orderedFileURLs.map(\.standardizedFileURL)
        if let index = orderedFileURLs.firstIndex(where: { $0.standardizedFileURL == url.standardizedFileURL }) { siblingIndex = index }
        else { self.orderedFileURLs = [url.standardizedFileURL] + orderedFileURLs.map(\.standardizedFileURL); siblingIndex = 0 }
        let window = ListerWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "File Inspector"
        window.minSize = NSSize(width: 680, height: 460)
        super.init(window: window)
        (window as? ListerWindow)?.onKeyDown = { [weak self] event in self?.handleKey(event) ?? false }
        window.delegate = self
        buildInterface()
        loadPreview()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    var onWillClose: (() -> Void)?

    func inspect(_ url: URL) {
        let standardized = url.standardizedFileURL
        guard self.url != standardized else {
            if window?.isVisible != true { loadPreview() }
            showWindow(self)
            window?.makeKeyAndOrderFront(self)
            return
        }
        inspectionTask?.cancel()
        findTask?.cancel()
        currentOffset = 0
        if let index = orderedFileURLs.firstIndex(of: standardized) { siblingIndex = index }
        checksumGeneration = UUID()
        checksumTask?.cancel()
        verificationTask?.cancel()
        checksumTask = nil
        verificationTask = nil
        checksumResult = nil
        inspection = nil
        inspectionError = nil
        self.url = standardized
        window?.title = "File Inspector — \(standardized.lastPathComponent)"
        digestStatus.stringValue = "SHA-256 has not been computed."
        loadPreview()
    }
    func inspect(_ url: URL, orderedFileURLs: [URL]) {
        let standardized = url.standardizedFileURL
        self.orderedFileURLs = orderedFileURLs.map(\.standardizedFileURL)
        if let index = self.orderedFileURLs.firstIndex(of: standardized) {
            siblingIndex = index
        } else {
            self.orderedFileURLs.insert(standardized, at: 0)
            siblingIndex = 0
        }
        inspect(standardized)
    }

    func windowWillClose(_ notification: Notification) {
        onWillClose?()
        inspectionGeneration = UUID()
        checksumGeneration = UUID()
        inspectionTask?.cancel()
        findTask?.cancel()
        checksumTask?.cancel()
        verificationTask?.cancel()
        inspectionTask = nil
        checksumTask = nil
        verificationTask = nil
    }

    private func buildInterface() {
        modeChoice.selectedSegment = 0
        modeChoice.target = self
        modeChoice.action = #selector(modeChanged(_:))
        modeChoice.setAccessibilityIdentifier("inspector-mode")

        prefixChoice.addItems(withTitles: ["64 KiB", "256 KiB", "1 MiB"])
        prefixChoice.item(at: 0)?.representedObject = 64 * 1024
        prefixChoice.item(at: 1)?.representedObject = 256 * 1024
        prefixChoice.item(at: 2)?.representedObject = 1024 * 1024
        prefixChoice.selectItem(at: 0)
        prefixChoice.target = self
        prefixChoice.action = #selector(prefixChanged(_:))

        let encodings: [(String, InspectorTextEncoding?)] = [
            ("Auto", nil), ("UTF-8", .utf8), ("UTF-16 LE", .utf16LittleEndian),
            ("UTF-16 BE", .utf16BigEndian), ("ISO Latin-1", .isoLatin1),
            ("Windows-1250", .windowsCP1250), ("Windows-1252", .windowsCP1252),
            ("MacRoman", .macRoman)
        ]
        for (title, encoding) in encodings {
            fallbackChoice.addItem(withTitle: title)
            fallbackChoice.lastItem?.representedObject = encoding?.rawValue
        }
        fallbackChoice.selectItem(at: 0)
        fallbackChoice.target = self
        fallbackChoice.action = #selector(fallbackChanged(_:))
        fallbackChoice.setAccessibilityIdentifier("inspector-fallback-encoding")

        textView.isEditable = false
        textView.isSelectable = true
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textContainer?.widthTracksTextView = wordWrap
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.setAccessibilityIdentifier("inspector-text-view")
        let scroll = contentScroll
        scroll.setAccessibilityIdentifier("inspector-content-scroll")
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("hex-dump"))
        column.title = ""
        column.width = 920
        hexTable.addTableColumn(column)
        hexTable.headerView = nil
        hexTable.rowHeight = 18
        hexTable.gridStyleMask = [.solidHorizontalGridLineMask]
        hexTable.dataSource = self
        hexTable.delegate = self
        hexTable.setAccessibilityIdentifier("inspector-hex-table")

        fileInfo.setAccessibilityIdentifier("inspector-prefix-status")
        fileInfo.lineBreakMode = .byTruncatingMiddle
        fileInfo.maximumNumberOfLines = 2
        expectedHashField.placeholderString = "Expected SHA-256 (64 hex characters)"
        expectedHashField.setAccessibilityIdentifier("inspector-expected-hash")
        computeButton.target = self
        computeButton.action = #selector(computeHash(_:))
        computeButton.setAccessibilityIdentifier("inspector-compute-hash")
        verifyButton.target = self
        verifyButton.action = #selector(verifyHash(_:))
        verifyButton.setAccessibilityIdentifier("inspector-verify-hash")
        verifyButton.isEnabled = false
        computeButton.isEnabled = false
        digestStatus.setAccessibilityIdentifier("inspector-digest-result")
        digestStatus.lineBreakMode = .byTruncatingMiddle
        digestStatus.maximumNumberOfLines = 2
        hashProgress.isIndeterminate = true
        hashProgress.controlSize = .small
        hashProgress.isDisplayedWhenStopped = false

        let modeRow = NSStackView(views: [modeChoice, labeled("Prefix", prefixChoice), labeled("UTF-8 first; fallback", fallbackChoice)])
        modeRow.orientation = .horizontal
        modeRow.spacing = 14
        modeRow.alignment = .centerY
        let hashRow = NSStackView(views: [computeButton, expectedHashField, verifyButton, hashProgress])
        hashRow.orientation = .horizontal
        hashRow.spacing = 8
        hashRow.alignment = .centerY
        let stack = NSStackView(views: [modeRow, fileInfo, scroll, hashRow, digestStatus])
        stack.orientation = .vertical
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        window?.contentView?.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window!.contentView!.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: window!.contentView!.trailingAnchor),
            stack.topAnchor.constraint(equalTo: window!.contentView!.topAnchor),
            stack.bottomAnchor.constraint(equalTo: window!.contentView!.bottomAnchor),
            modeRow.heightAnchor.constraint(equalToConstant: 30),
            fileInfo.heightAnchor.constraint(equalToConstant: 34),
            hashRow.heightAnchor.constraint(equalToConstant: 32),
            digestStatus.heightAnchor.constraint(equalToConstant: 34),
            modeChoice.widthAnchor.constraint(equalToConstant: 140),
            computeButton.widthAnchor.constraint(equalToConstant: 142),
            verifyButton.widthAnchor.constraint(equalToConstant: 74),
            hashProgress.widthAnchor.constraint(equalToConstant: 32)
        ])
        window?.title = "File Inspector — \(url.lastPathComponent)"
    }

    private func labeled(_ title: String, _ control: NSView) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11)
        let group = NSStackView(views: [label, control])
        group.orientation = .vertical
        group.spacing = 2
        group.alignment = .leading
        return group
    }

    private func loadPreview() {
        let ext = url.pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "gif", "tif", "tiff", "bmp", "heic", "webp"].contains(ext) { modeChoice.selectedSegment = 2 }
        else if ["pdf", "mov", "mp4", "m4v", "mp3", "wav", "aiff", "doc", "docx", "xls", "xlsx", "ppt", "pptx"].contains(ext) { modeChoice.selectedSegment = 3 }
        else if modeChoice.selectedSegment > 1 { modeChoice.selectedSegment = 0 }
        pagedReader = try? PagedFileReader(url: url)
        inspectionTask?.cancel()
        let generation = UUID()
        inspectionGeneration = generation
        inspection = nil
        let limit = prefixChoice.selectedItem?.representedObject as? Int ?? LocalFileInspector.defaultPrefixLimit
        let selectedEncoding = fallbackChoice.selectedItem?.representedObject as? String
        let fallback = selectedEncoding.flatMap(InspectorTextEncoding.init(rawValue:))
        let request = FileInspectionRequest(url: url, prefixLimit: limit, fallbackEncoding: fallback)
        fileSummary = "Reading at most \(ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file))…"
        fileInfo.stringValue = fileSummary
        textView.string = ""
        updateHashControls()
        inspectionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.inspector.inspect(request)
                guard !Task.isCancelled, self.inspectionGeneration == generation else { return }
                self.inspection = result
                if result.text == nil && self.modeChoice.selectedSegment == 0 { self.modeChoice.selectedSegment = 1 }
                let size = ByteCountFormatter.string(fromByteCount: Int64(clamping: result.fileSize), countStyle: .file)
                let read = ByteCountFormatter.string(fromByteCount: Int64(result.bytesRead), countStyle: .file)
                self.fileSummary = result.isTruncated
                    ? "PREFIX TRUNCATED — showing first \(read) of \(size)"
                    : "Complete preview — \(size) (\(read) read)"
                self.renderInspection()
                self.updateHashControls()
                self.inspectionTask = nil
            } catch {
                guard self.inspectionGeneration == generation else { return }
                self.inspectionError = error
                self.fileSummary = "Inspection failed: \(error.localizedDescription)"
                self.fileInfo.stringValue = fileSummary
                self.textView.string = ""
                self.updateHashControls()
                self.inspectionTask = nil
            }
        }
    }

    private func renderInspection() {
        guard let inspection else { return }
        fileInfo.stringValue = fileSummary
        if modeChoice.selectedSegment == 2 {
            contentScroll.documentView = imageView
            let imageURL = url
            let generation = inspectionGeneration
            Task.detached(priority: .userInitiated) { [weak self] in
                let image = NSImage(contentsOf: imageURL)
                await MainActor.run {
                    guard let self, self.inspectionGeneration == generation, self.modeChoice.selectedSegment == 2 else { return }
                    self.imageView.image = image
                    self.imageView.imageScaling = .scaleProportionallyUpOrDown
                    if let representation = image?.representations.first {
                        self.fileInfo.stringValue = self.fileSummary + " · Image \(representation.pixelsWide) × \(representation.pixelsHigh)"
                    } else { self.fileInfo.stringValue = self.fileSummary + " · Unable to decode image" }
                }
            }
        } else if modeChoice.selectedSegment == 3 {
            if let quickLookView {
                quickLookView.previewItem = FileURLPreviewItem(url: url)
                quickLookView.refreshPreviewItem()
                contentScroll.documentView = quickLookView
            } else {
                contentScroll.documentView = textView
                textView.string = "Quick Look is unavailable for this system."
            }
        } else if modeChoice.selectedSegment == 1 {
            contentScroll.documentView = hexTable
            hexTable.reloadData()
        } else if let text = inspection.text {
            contentScroll.documentView = textView
            textView.string = text
            if let encoding = inspection.textEncodingUsed { fileInfo.stringValue += " · Text: \(encoding.displayName)" }
        } else {
            contentScroll.documentView = textView
            textView.string = "The prefix is not valid text. Select an encoding or switch to Hex."
        }
    }
    func numberOfRows(in tableView: NSTableView) -> Int {
        guard tableView === hexTable, let size = inspection?.fileSize else { return 0 }
        return Int((size + 15) / 16)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard tableView === hexTable else { return nil }
        let field = NSTextField(labelWithString: "")
        field.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        field.lineBreakMode = .byClipping
        field.identifier = NSUserInterfaceItemIdentifier("hex-\(inspectionGeneration.uuidString)-\(row)")
        guard let reader = pagedReader else { return field }
        let identity = field.identifier
        let generation = inspectionGeneration
        let offset = UInt64(row) * 16
        Task.detached(priority: .userInitiated) { [weak self, weak field] in
            do {
                let data = try reader.read(offset: offset, count: 16)
                let line = PagedFileReader.formatHexRow(data, offset: offset)
                await MainActor.run {
                    guard let self, let field, self.inspectionGeneration == generation, field.identifier == identity else { return }
                    field.stringValue = line
                }
            } catch { }
        }
        return field
    }
    private func setImageScale(actualSize: Bool) {
        guard let size = imageView.image?.size else { return }
        if actualSize {
            imageView.imageScaling = .scaleNone
            imageView.setFrameSize(NSSize(width: size.width * imageZoom, height: size.height * imageZoom))
        } else {
            imageZoom = 1
            imageView.imageScaling = .scaleProportionallyUpOrDown
        }
    }

    @objc private func modeChanged(_ sender: Any?) { renderInspection() }
    @objc private func prefixChanged(_ sender: Any?) { loadPreview() }
    @objc private func fallbackChanged(_ sender: Any?) { loadPreview() }
    private func handleKey(_ event: NSEvent) -> Bool {
        let command = event.modifierFlags.contains(.command)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if key == "\u{1b}" { close(); return true }
        if key == "n" { moveSibling(1); return true }
        if key == "p" { moveSibling(-1); return true }
        if key == "w" { wordWrap.toggle(); textView.textContainer?.widthTracksTextView = wordWrap; return true }
        if ["1", "2", "3", "4"].contains(key) {
            modeChoice.selectedSegment = Int(key)! - 1
            renderInspection()
            return true
        }
        if command && key == "f" { promptFind(); return true }
        if command && key == "g" { runFind(from: currentOffset &+ 1, backwards: event.modifierFlags.contains(.shift)); return true }
        if command && key == "l" { promptGoTo(); return true }
        if modeChoice.selectedSegment == 2 && key == "a" { setImageScale(actualSize: true); return true }
        if modeChoice.selectedSegment == 2 && key == "f" { setImageScale(actualSize: false); return true }
        if modeChoice.selectedSegment == 2 && (key == "+" || key == "=" || key == "-") {
            imageZoom = max(0.1, min(8, imageZoom + (key == "-" ? -0.1 : 0.1)))
            setImageScale(actualSize: true)
            return true
        }
        if command && (key == "+" || key == "=" || key == "-") {
            fontSize = max(6, min(48, fontSize + (key == "-" ? -1 : 1)))
            textView.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
            return true
        }
        if event.keyCode == 98 { promptFind(); return true }
        if event.keyCode == 99 { runFind(from: currentOffset &+ 1, backwards: event.modifierFlags.contains(.shift)); return true }
        if event.keyCode == 121 { loadPage(at: currentOffset &+ UInt64(PagedFileReader.defaultPageSize)); return true }
        if event.keyCode == 116 { loadPage(at: currentOffset > UInt64(PagedFileReader.defaultPageSize) ? currentOffset - UInt64(PagedFileReader.defaultPageSize) : 0); return true }
        return false
    }

    private func moveSibling(_ delta: Int) {
        let target = siblingIndex + delta
        guard orderedFileURLs.indices.contains(target) else { return }
        siblingIndex = target
        inspect(orderedFileURLs[target])
    }

    private func promptFind() {
        let alert = NSAlert()
        alert.messageText = "Find"
        let field = NSTextField(string: searchText)
        let caseButton = NSButton(checkboxWithTitle: "Case sensitive", target: nil, action: nil)
        caseButton.state = caseSensitive ? .on : .off
        let hexButton = NSButton(checkboxWithTitle: "Search hexadecimal bytes", target: nil, action: nil)
        hexButton.state = hexSearch ? .on : .off
        let options = NSStackView(views: [field, caseButton, hexButton])
        options.orientation = .vertical
        alert.accessoryView = options
        alert.addButton(withTitle: "Find Next")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        searchText = field.stringValue
        caseSensitive = caseButton.state == .on
        hexSearch = hexButton.state == .on
        runFind(from: currentOffset)

    }
    private func promptGoTo() {
        let alert = NSAlert()
        alert.messageText = "Go to line or offset"
        let field = NSTextField(string: "")
        field.placeholderString = "line:123 or offset:0x1000"
        alert.accessoryView = field
        alert.addButton(withTitle: "Go")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let value = field.stringValue
        let generation = inspectionGeneration
        let url = self.url
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let reader = try PagedFileReader(url: url)
                let target: UInt64?
                if value.lowercased().hasPrefix("line:") {
                    target = try reader.offset(forLine: UInt64(String(value.dropFirst(5))) ?? 1)
                } else {
                    let raw = value.lowercased().replacingOccurrences(of: "offset:", with: "")
                    target = UInt64(raw.hasPrefix("0x") ? String(raw.dropFirst(2)) : raw, radix: raw.hasPrefix("0x") ? 16 : 10)
                }
                await MainActor.run {
                    guard let self, self.inspectionGeneration == generation, let target else { return }
                    self.currentOffset = min(target, reader.fileSize)
                    self.loadPage(at: self.currentOffset)
                }
            } catch { }
        }
    }
    private func runFind(from offset: UInt64, backwards: Bool = false) {
        findTask?.cancel()
        let url = self.url
        let query = searchText
        let mode: InspectorSearchMode = hexSearch ? .hexadecimal : .text
        let sensitive = caseSensitive
        let encoding = selectedEncoding
        let backwardsSearch = backwards
        let generation = inspectionGeneration
        findTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let reader = try PagedFileReader(url: url)
                let found = try reader.find(query, from: offset, backwards: backwardsSearch, caseSensitive: sensitive, mode: mode, encoding: encoding)
                await MainActor.run {
                    guard let self, self.inspectionGeneration == generation else { return }
                    if let found { self.currentOffset = found; self.loadPage(at: found) }
                    else { NSSound.beep() }
                    self.findTask = nil
                }
            } catch { }
        }
    }

    private func loadPage(at offset: UInt64) {
        let url = self.url
        let generation = inspectionGeneration
        let encoding = selectedEncoding
        let hex = modeChoice.selectedSegment == 1
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                if hex {
                    await MainActor.run {
                        guard let self, self.inspectionGeneration == generation else { return }
                        self.currentOffset = offset
                        let row = Int(offset / 16)
                        if row < self.hexTable.numberOfRows { self.hexTable.scrollRowToVisible(row) }
                    }
                } else {
                    let reader = try PagedFileReader(url: url)
                    let data = try reader.readPage(at: offset)
                    let decoded = PagedFileReader.decode(data, encoding: encoding)
                    await MainActor.run {
                        guard let self, self.inspectionGeneration == generation else { return }
                        self.currentOffset = offset
                        self.textView.string = decoded.text
                    }
                }
            } catch { }
        }
    }

    private var selectedEncoding: InspectorTextEncoding? {
        (fallbackChoice.selectedItem?.representedObject as? String).flatMap(InspectorTextEncoding.init(rawValue:))
    }

    @objc private func computeHash(_ sender: Any?) {
        guard inspection != nil, checksumTask == nil, verificationTask == nil else { return }
        startHashWork(status: "Computing SHA-256…")
        let generation = checksumGeneration
        let url = self.url
        let task = Task.detached(priority: .utility) { try Checksums.sha256(of: url) }
        checksumTask = task
        Task { @MainActor [weak self] in
            do {
                let result = try await task.value
                guard let self, self.checksumGeneration == generation else { return }
                self.checksumResult = result
                self.digestStatus.stringValue = "SHA-256: \(result.sha256.lowercased()) · \(result.bytesRead) bytes read"
                self.finishHashWork()
            } catch {
                guard let self, self.checksumGeneration == generation else { return }
                self.digestStatus.stringValue = "SHA-256 failed: \(error.localizedDescription)"
                self.finishHashWork()
            }
        }
    }

    @objc private func verifyHash(_ sender: Any?) {
        guard inspection != nil, checksumTask == nil, verificationTask == nil else { return }
        startHashWork(status: "Verifying SHA-256…")
        let url = self.url
        let generation = checksumGeneration
        let expected = expectedHashField.stringValue
        let task = Task.detached(priority: .utility) { try Checksums.verify(url, expectedSHA256: expected) }
        verificationTask = task
        Task { @MainActor [weak self] in
            do {
                let matches = try await task.value
                guard let self, self.checksumGeneration == generation else { return }
                let result = matches ? "SHA-256 matches the expected digest." : "SHA-256 does not match the expected digest."
                let computed = self.checksumResult.map { " Last computed: \($0.sha256.lowercased()) (\($0.bytesRead) bytes)." } ?? ""
                self.digestStatus.stringValue = result + computed
                self.finishHashWork()
            } catch {
                guard let self, self.checksumGeneration == generation else { return }
                self.digestStatus.stringValue = error.localizedDescription
                self.finishHashWork()
            }
        }
    }

    private func startHashWork(status message: String) {
        checksumGeneration = UUID()
        computeButton.isEnabled = false
        verifyButton.isEnabled = false
        hashProgress.startAnimation(nil)
        digestStatus.stringValue = message
    }

    private func finishHashWork() {
        checksumTask = nil
        verificationTask = nil
        hashProgress.stopAnimation(nil)
        updateHashControls()
    }

    private func updateHashControls() {
        let enabled = inspection != nil && inspectionError == nil && checksumTask == nil && verificationTask == nil
        computeButton.isEnabled = enabled
        verifyButton.isEnabled = enabled
    }
}
@MainActor
private final class ListerWindow: NSWindow {
    var onKeyDown: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown?(event) == true { return }
        super.sendEvent(event)
    }

    override func keyDown(with event: NSEvent) { super.keyDown(with: event) }
}
private final class FileURLPreviewItem: NSObject, QLPreviewItem {
    let previewItemURL: URL?
    let previewItemTitle: String?

    init(url: URL) {
        previewItemURL = url
        previewItemTitle = url.lastPathComponent
    }
}
