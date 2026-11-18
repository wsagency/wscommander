import AppKit
import QuickLookUI
import WebKit
import WscommanderCore

@MainActor
final class FileInspectorWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, WKNavigationDelegate {
    private let commandDispatcher: CommandDispatcher
    private var url: URL
    private var orderedFileURLs: [URL]
    private var siblingIndex: Int
    private let inspector = LocalFileInspector()
    private let modeChoice = NSSegmentedControl(labels: [
        String(localized: "Text", comment: "Lister display mode for text."),
        String(localized: "Hex", comment: "Lister display mode for hexadecimal bytes."),
        String(localized: "Image", comment: "Lister display mode for images."),
        String(localized: "Preview", comment: "Lister display mode using Quick Look."),
        String(localized: "Web", comment: "Lister display mode for HTML pages.")
    ], trackingMode: .selectOne, target: nil, action: nil)
    private let prefixChoice = NSPopUpButton()
    private let fallbackChoice = NSPopUpButton()
    private let fileInfo = NSTextField(wrappingLabelWithString: String(localized: "Reading a bounded file prefix…", comment: "Lister status while reading the start of a file."))
    private let textView = NSTextView()
    private let expectedHashField = NSTextField()
    private let computeButton = NSButton(title: String(localized: "Compute SHA-256", comment: "Button to compute the selected file's SHA-256 checksum."), target: nil, action: nil)
    private let verifyButton = NSButton(title: String(localized: "Verify", comment: "Button to verify a checksum."), target: nil, action: nil)
    private let digestStatus = NSTextField(wrappingLabelWithString: String(localized: "SHA-256 has not been computed.", comment: "Initial status before computing a checksum."))
    private let hashProgress = NSProgressIndicator()
    private let imageView = NSImageView()
    private var imageZoom: CGFloat = 1
    private let contentScroll = NSScrollView()
    private let quickLookView: QLPreviewView? = QLPreviewView(frame: .zero, style: .normal)
    private let webView = WKWebView()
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
    private var wholeWords = false
    private var regularExpression = false
    private var hexSearch = false
    private var findTask: Task<Void, Never>?
    private var selectedSearchRange: Range<UInt64>?
    /// The file that is shown was chosen, or read again, by an automation client (`run_command`
    /// with Next File, Previous File, or Reload). It is then shown by this process alone: as
    /// text, hex, or an image, never by WebKit or Quick Look, which run a page's scripts or
    /// request what it refers to. This holds until the user opens a file, moves to one, or
    /// chooses Web or Preview: those are the user's decisions.
    private(set) var showsAutomationChosenFile = false
    var isImageMode: Bool { modeChoice.selectedSegment == 2 }
    var canAdjustInspectorFont: Bool { modeChoice.selectedSegment == 0 || modeChoice.selectedSegment == 1 }
    init(url: URL, orderedFileURLs: [URL] = [], commandDispatcher: CommandDispatcher,
         wordWrap: Bool = true, fontSize: CGFloat = 12,
         onViewSettingsChanged: ((Bool, CGFloat) -> Void)? = nil) {
        self.url = url.standardizedFileURL
        self.commandDispatcher = commandDispatcher
        self.wordWrap = wordWrap
        self.fontSize = max(6, min(48, fontSize))
        self.onViewSettingsChanged = onViewSettingsChanged
        self.orderedFileURLs = orderedFileURLs.map(\.standardizedFileURL)
        if let index = orderedFileURLs.firstIndex(where: { $0.standardizedFileURL == url.standardizedFileURL }) { siblingIndex = index }
        else { self.orderedFileURLs = [url.standardizedFileURL] + orderedFileURLs.map(\.standardizedFileURL); siblingIndex = 0 }
        let window = ListerWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = String(localized: "File Inspector", comment: "Lister window title.")
        window.minSize = NSSize(width: 680, height: 460)
        super.init(window: window)
        (window as? ListerWindow)?.onKeyDown = { [weak self] event in
            if event.type == .keyDown, event.keyCode == 53, let self, let task = self.findTask {
                task.cancel()
                self.findTask = nil
                self.fileInfo.stringValue = String(localized: "Search cancelled.", comment: "Lister status when the current search is cancelled.")
                return true
            }
            return self?.commandDispatcher.route(event, scope: .lister) ?? false
        }
        window.delegate = self
        buildInterface()
        loadPreview()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    var onWillClose: (() -> Void)?
    var onViewSettingsChanged: ((Bool, CGFloat) -> Void)?

    func inspect(_ url: URL) {
        showsAutomationChosenFile = commandDispatcher.isInvokingForAutomation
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
        window?.title = String(localized: "File Inspector — \(standardized.lastPathComponent)", comment: "Lister window title with the current file name.")
        digestStatus.stringValue = String(localized: "SHA-256 has not been computed.", comment: "Initial status before computing a checksum.")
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
        modeChoice.setWidth(60, forSegment: 0)
        modeChoice.setWidth(125, forSegment: 1)
        modeChoice.setWidth(60, forSegment: 2)
        modeChoice.setWidth(75, forSegment: 3)
        modeChoice.setWidth(60, forSegment: 4)
        modeChoice.target = self
        modeChoice.action = #selector(modeChanged(_:))
        modeChoice.setAccessibilityIdentifier("inspector-mode")
        modeChoice.setAccessibilityLabel(String(localized: "Lister display mode", comment: "Accessibility label for selecting the Lister display mode."))

        prefixChoice.addItems(withTitles: ["64 KiB", "256 KiB", "1 MiB"])
        prefixChoice.item(at: 0)?.representedObject = 64 * 1024
        prefixChoice.item(at: 1)?.representedObject = 256 * 1024
        prefixChoice.item(at: 2)?.representedObject = 1024 * 1024
        prefixChoice.selectItem(at: 0)
        prefixChoice.target = self
        prefixChoice.action = #selector(prefixChanged(_:))

        let encodings: [(String, InspectorTextEncoding?)] = [
            (String(localized: "Auto", comment: "Automatic text encoding selection."), nil), ("UTF-8", .utf8), ("UTF-16 LE", .utf16LittleEndian),
            ("UTF-16 BE", .utf16BigEndian), (String(localized: "ISO Latin-1", comment: "Text encoding option."), .isoLatin1),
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
        prefixChoice.setAccessibilityLabel(String(localized: "Preview prefix size", comment: "Accessibility label for selecting the Lister preview prefix size."))
        fallbackChoice.setAccessibilityLabel(String(localized: "Text encoding", comment: "Accessibility label for selecting the Lister text encoding."))

        textView.isEditable = false
        textView.isSelectable = true
        textView.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        textView.textContainer?.widthTracksTextView = wordWrap
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.setAccessibilityIdentifier("inspector-text-view")
        textView.setAccessibilityLabel(String(localized: "File text preview", comment: "Accessibility label for the Lister text preview."))
        webView.navigationDelegate = self
        webView.setAccessibilityIdentifier("inspector-web-view")
        webView.setAccessibilityLabel(String(localized: "HTML file preview", comment: "Accessibility label for the Lister HTML preview."))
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
        column.title = String(localized: "Offset and hexadecimal bytes", comment: "Lister hexadecimal table column heading.")
        hexTable.rowHeight = 18
        hexTable.allowsMultipleSelection = true
        hexTable.gridStyleMask = [.solidHorizontalGridLineMask]
        hexTable.dataSource = self
        hexTable.delegate = self
        hexTable.setAccessibilityIdentifier("inspector-hex-table")
        hexTable.setAccessibilityLabel(String(localized: "Hexadecimal file contents", comment: "Accessibility label for the Lister hexadecimal table."))

        fileInfo.setAccessibilityIdentifier("inspector-prefix-status")
        fileInfo.setAccessibilityLabel(String(localized: "File information", comment: "Accessibility label for Lister file metadata and preview status."))
        fileInfo.lineBreakMode = .byTruncatingMiddle
        fileInfo.maximumNumberOfLines = 2
        expectedHashField.placeholderString = String(localized: "Expected SHA-256 (64 hex characters)", comment: "Placeholder for the expected SHA-256 value.")
        expectedHashField.setAccessibilityIdentifier("inspector-expected-hash")
        expectedHashField.setAccessibilityLabel(String(localized: "Expected SHA-256", comment: "Accessibility label for the expected file checksum field."))
        computeButton.target = self
        computeButton.action = #selector(computeHash(_:))
        computeButton.setAccessibilityIdentifier("inspector-compute-hash")
        verifyButton.target = self
        verifyButton.action = #selector(verifyHash(_:))
        verifyButton.setAccessibilityIdentifier("inspector-verify-hash")
        verifyButton.isEnabled = false
        computeButton.isEnabled = false
        digestStatus.setAccessibilityIdentifier("inspector-digest-result")
        digestStatus.setAccessibilityLabel(String(localized: "SHA-256 result", comment: "Accessibility label for checksum verification results."))
        hashProgress.setAccessibilityLabel(String(localized: "Computing SHA-256", comment: "Accessibility label for checksum progress."))
        imageView.setAccessibilityLabel(String(localized: "Image preview", comment: "Accessibility label for the Lister image preview."))
        digestStatus.lineBreakMode = .byTruncatingMiddle
        digestStatus.maximumNumberOfLines = 2
        hashProgress.isIndeterminate = true
        hashProgress.controlSize = .small
        hashProgress.isDisplayedWhenStopped = false

        let modeRow = NSStackView(views: [modeChoice, labeled(String(localized: "Prefix", comment: "Label for the number of bytes read for a preview."), prefixChoice), labeled(String(localized: "UTF-8 first; fallback", comment: "Label for the preferred and fallback text encoding."), fallbackChoice)])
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
            modeChoice.widthAnchor.constraint(equalToConstant: 380),
            computeButton.widthAnchor.constraint(equalToConstant: 142),
            verifyButton.widthAnchor.constraint(equalToConstant: 74),
            hashProgress.widthAnchor.constraint(equalToConstant: 32)
        ])
        window?.title = String(localized: "File Inspector — \(url.lastPathComponent)", comment: "Lister window title with the current file name.")
        window?.initialFirstResponder = modeChoice
        modeChoice.nextKeyView = prefixChoice
        prefixChoice.nextKeyView = fallbackChoice
        fallbackChoice.nextKeyView = expectedHashField
        expectedHashField.nextKeyView = computeButton
        computeButton.nextKeyView = verifyButton
        verifyButton.nextKeyView = textView
        textView.nextKeyView = hexTable
        hexTable.nextKeyView = modeChoice
    }

    private func labeled(_ title: String, _ control: NSView) -> NSStackView {
        control.setAccessibilityLabel(title)
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11)
        let group = NSStackView(views: [label, control])
        group.orientation = .vertical
        group.spacing = 2
        group.alignment = .leading
        return group
    }

    private func loadPreview() {
        pagedReader = try? PagedFileReader(url: url)
        let prefix: Data?
        if let pagedReader { prefix = try? pagedReader.read(offset: 0, count: 16) }
        else { prefix = nil }
        var format = ListerFormatClassifier.mode(for: url, prefix: prefix)
        if showsAutomationChosenFile { format = ListerFormatClassifier.inertMode(for: format) }
        switch format {
        case .text: modeChoice.selectedSegment = 0
        case .hex: modeChoice.selectedSegment = 1
        case .image: modeChoice.selectedSegment = 2
        case .preview: modeChoice.selectedSegment = 3
        case .web: modeChoice.selectedSegment = 4
        }
        inspectionTask?.cancel()
        let generation = UUID()
        inspectionGeneration = generation
        inspection = nil
        let limit = prefixChoice.selectedItem?.representedObject as? Int ?? LocalFileInspector.defaultPrefixLimit
        let selectedEncoding = fallbackChoice.selectedItem?.representedObject as? String
        let fallback = selectedEncoding.flatMap(InspectorTextEncoding.init(rawValue:))
        let request = FileInspectionRequest(url: url, prefixLimit: limit, fallbackEncoding: fallback)
        fileSummary = String(localized: "Reading at most \(ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file))…", comment: "Lister status while reading a file prefix up to the byte limit.")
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
                    ? String(localized: "PREFIX TRUNCATED — showing first \(read) of \(size)", comment: "Lister status indicating the file preview prefix was truncated.")
                    : String(localized: "Complete preview — \(size) (\(read) read)", comment: "Lister status with the full file size and number of bytes read.")
                self.renderInspection()
                self.updateHashControls()
                self.inspectionTask = nil
            } catch {
                guard self.inspectionGeneration == generation else { return }
                self.inspectionError = error
                self.fileSummary = String(localized: "Inspection failed: \(error.localizedDescription)", comment: "Lister error status with the inspection failure reason.")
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
        // Quick Look and WebKit are not given a file an automation client chose.
        if showsAutomationChosenFile, modeChoice.selectedSegment >= 3 { modeChoice.selectedSegment = 0 }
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
                        self.fileInfo.stringValue = self.fileSummary + String(localized: " · Image \(representation.pixelsWide) × \(representation.pixelsHigh)", comment: "Inspector file summary suffix with image pixel dimensions.")
                    } else { self.fileInfo.stringValue = self.fileSummary + String(localized: " · Unable to decode image", comment: "Inspector file summary suffix for an undecodable image.") }
                }
            }
        } else if modeChoice.selectedSegment == 3 {
            if let quickLookView {
                quickLookView.previewItem = FileURLPreviewItem(url: url)
                quickLookView.refreshPreviewItem()
                contentScroll.documentView = quickLookView
            } else {
                contentScroll.documentView = textView
                textView.string = String(localized: "Quick Look is unavailable for this system.", comment: "Message shown when Quick Look is unavailable.")
            }
        } else if modeChoice.selectedSegment == 4 {
            contentScroll.documentView = webView
            if webView.url?.standardizedFileURL != url {
                if webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent()) == nil {
                    fallBackToTextAfterWebFailure()
                }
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
            textView.string = String(localized: "The prefix is not valid text. Select an encoding or switch to Hex.", comment: "Lister message for a file prefix that cannot be decoded as text.")
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fallBackToTextAfterWebFailure()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fallBackToTextAfterWebFailure()
    }

    private func fallBackToTextAfterWebFailure() {
        guard modeChoice.selectedSegment == 4 else { return }
        modeChoice.selectedSegment = 0
        renderInspection()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        guard tableView === hexTable, let size = inspection?.fileSize else { return 0 }
        return Int((size + 15) / 16)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard tableView === hexTable else { return nil }
        let field = NSTextField(labelWithString: "")
        field.isSelectable = true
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

    @objc private func modeChanged(_ sender: Any?) {
        // The user's click on Preview or Web is the user's decision to show the file that way.
        if modeChoice.selectedSegment >= 3 { showsAutomationChosenFile = false }
        renderInspection()
        focusInspectorContent()
    }
    @objc private func prefixChanged(_ sender: Any?) { loadPreview() }
    @objc private func fallbackChanged(_ sender: Any?) { loadPreview() }
    func closeInspector() { close() }
    func moveToNextFile() { moveSibling(1) }
    func moveToPreviousFile() { moveSibling(-1) }
    func toggleInspectorWordWrap() {
        wordWrap.toggle()
        textView.textContainer?.widthTracksTextView = wordWrap
        onViewSettingsChanged?(wordWrap, fontSize)
    }
    func showInspectorFind() { promptFind() }
    func performInspectorSearch(_ query: String, mode: InspectorSearchMode = .text, backwards: Bool = false) {
        searchText = query
        hexSearch = mode == .hexadecimal
        caseSensitive = true
        wholeWords = false
        regularExpression = false
        runFind(from: backwards ? currentOffset : currentOffset, backwards: backwards)
    }
    func navigateInspector(toOffset input: String) -> Bool {
        let raw = input.lowercased().hasPrefix("offset:") ? String(input.dropFirst(7)) : input
        let isHex = raw.lowercased().hasPrefix("0x")
        let digits = isHex ? String(raw.dropFirst(2)) : raw
        guard let offset = UInt64(digits, radix: isHex ? 16 : 10) else { return false }
        currentOffset = min(offset, pagedReader?.fileSize ?? offset)
        selectedSearchRange = nil
        fileInfo.stringValue = String(localized: "Byte offset \(currentOffset)", comment: "Lister status after navigating to a byte offset.")
        loadPage(at: currentOffset)
        return true
    }
    func findNextInInspector(backwards: Bool = false) {
        runFind(from: backwards ? currentOffset : currentOffset &+ 1, backwards: backwards)
    }
    func showInspectorGoToOffset() { promptGoTo() }
    func setInspectorMode(_ index: Int) {
        guard (0..<5).contains(index) else { return }
        if index >= 3 {
            // Preview and Web are the user's to choose; `run_command` refuses both commands as well.
            guard !commandDispatcher.isInvokingForAutomation else { return }
            showsAutomationChosenFile = false
        }
        modeChoice.selectedSegment = index
        renderInspection()
        focusInspectorContent()
    }
    func showImageActualSize() { setImageScale(actualSize: true) }
    func fitInspectorImage() { setImageScale(actualSize: false) }
    func zoomInspectorImage(by delta: CGFloat) {
        imageZoom = max(0.1, min(8, imageZoom + delta))
        setImageScale(actualSize: true)
    }
    func changeInspectorFontSize(by delta: CGFloat) {
        fontSize = max(6, min(48, fontSize + delta))
        textView.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        hexTable.reloadData()
        onViewSettingsChanged?(wordWrap, fontSize)
    }
    func resetInspectorFontSize() {
        fontSize = 12
        textView.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        hexTable.reloadData()
        onViewSettingsChanged?(wordWrap, fontSize)
    }
    func reloadInspectorFile() {
        // A client's reload reads the file as it is now, which may no longer be what the user opened.
        if commandDispatcher.isInvokingForAutomation { showsAutomationChosenFile = true }
        findTask?.cancel()
        currentOffset = 0
        selectedSearchRange = nil
        loadPreview()
    }
    func loadNextInspectorPage() { loadPage(at: currentOffset &+ UInt64(PagedFileReader.defaultPageSize)) }
    func loadPreviousInspectorPage() {
        let pageSize = UInt64(PagedFileReader.defaultPageSize)
        loadPage(at: currentOffset > pageSize ? currentOffset - pageSize : 0)
    }

    private func moveSibling(_ delta: Int) {
        let target = siblingIndex + delta
        guard orderedFileURLs.indices.contains(target) else { return }
        siblingIndex = target
        inspect(orderedFileURLs[target])
    }

    private func promptFind() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Find", comment: "Find alert title in the Lister.")
        let field = NSTextField(string: searchText)
        let caseButton = NSButton(checkboxWithTitle: String(localized: "Case sensitive", comment: "Find option to match letter case."), target: nil, action: nil)
        caseButton.state = caseSensitive ? .on : .off
        let wordsButton = NSButton(checkboxWithTitle: String(localized: "Whole words", comment: "Find option to match whole words only."), target: nil, action: nil)
        wordsButton.state = wholeWords ? .on : .off
        let regexButton = NSButton(checkboxWithTitle: String(localized: "Regular expression", comment: "Find option to use a regular expression."), target: nil, action: nil)
        regexButton.state = regularExpression ? .on : .off
        let hexButton = NSButton(checkboxWithTitle: String(localized: "Search hexadecimal bytes", comment: "Find option to search for hexadecimal byte values."), target: nil, action: nil)
        hexButton.state = hexSearch ? .on : .off
        let options = NSStackView(views: [field, caseButton, wordsButton, regexButton, hexButton])
        options.orientation = .vertical
        alert.accessoryView = options
        alert.addButton(withTitle: String(localized: "Find Next", comment: "Find the next match in the Lister."))
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel finding text in the Lister."))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        searchText = field.stringValue
        caseSensitive = caseButton.state == .on
        wholeWords = wordsButton.state == .on
        regularExpression = regexButton.state == .on
        hexSearch = hexButton.state == .on
        runFind(from: currentOffset)

    }
    private func promptGoTo() {
        let isHexMode = modeChoice.selectedSegment == 1
        let alert = NSAlert()
        alert.messageText = isHexMode
            ? String(localized: "Go to Offset", comment: "Go to byte offset alert title in the Lister.")
            : String(localized: "Go to Line", comment: "Go to line alert title in the Lister.")
        let field = NSTextField(string: "")
        field.placeholderString = isHexMode
            ? String(localized: "Byte offset (decimal or 0x hexadecimal)", comment: "Example input for a Lister byte offset.")
            : String(localized: "Line number", comment: "Example input for a Lister line number.")
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Go", comment: "Navigate to the requested line or file offset."))
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel navigation in the Lister."))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let lineInput = value.lowercased().hasPrefix("line:") || (!isHexMode && !value.lowercased().hasPrefix("offset:"))
        guard lineInput else {
            guard navigateInspector(toOffset: value) else {
                fileInfo.stringValue = String(localized: "Invalid line number or byte offset.", comment: "Lister status for invalid Go To input.")
                return
            }
            return
        }
        let raw = value.lowercased().hasPrefix("line:") ? String(value.dropFirst(5)) : value
        let generation = inspectionGeneration
        let url = self.url
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let reader = try PagedFileReader(url: url)
                let target = UInt64(raw).flatMap { $0 > 0 ? $0 : nil }
                let offset = try target.map { try reader.offset(forLine: $0) }
                await MainActor.run {
                    guard let self, self.inspectionGeneration == generation else { return }
                    guard let offset else {
                        self.fileInfo.stringValue = String(localized: "Invalid line number or byte offset.", comment: "Lister status for invalid Go To input.")
                        return
                    }
                    self.currentOffset = min(offset, reader.fileSize)
                    self.selectedSearchRange = nil
                    self.loadPage(at: self.currentOffset)
                }
            } catch {
                await MainActor.run {
                    guard let self, self.inspectionGeneration == generation else { return }
                    self.fileInfo.stringValue = String(localized: "Navigation failed: \(error.localizedDescription)", comment: "Lister status when Go To navigation fails.")
                }
            }
        }
    }
    private func runFind(from offset: UInt64, backwards: Bool = false) {
        findTask?.cancel()
        let url = self.url
        let query = searchText
        let mode: InspectorSearchMode = hexSearch ? .hexadecimal : .text
        let sensitive = caseSensitive
        let words = wholeWords
        let regex = regularExpression
        let encoding = selectedEncoding
        let backwardsSearch = backwards
        let generation = inspectionGeneration
        fileInfo.stringValue = String(localized: "Searching…", comment: "Lister status while searching file contents.")
        hashProgress.isIndeterminate = false
        hashProgress.doubleValue = 0
        hashProgress.startAnimation(nil)
        findTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let reader = try PagedFileReader(url: url)
                let searchOffset = backwardsSearch && offset == 0 ? reader.fileSize : offset
                let options = InspectorSearchOptions(mode: mode, encoding: encoding, caseSensitive: sensitive,
                                                     wholeWords: words, regularExpression: regex)
                let progress: @Sendable (Double) -> Void = { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.inspectionGeneration == generation else { return }
                        self.hashProgress.doubleValue = fraction
                    }
                }
                var match = try reader.search(query, from: searchOffset, backwards: backwardsSearch, options: options, progress: progress)
                let wrapped = match == nil && searchOffset != 0
                if wrapped {
                    match = try reader.search(query, from: backwardsSearch ? reader.fileSize : 0,
                                              backwards: backwardsSearch, options: options)
                }
                await MainActor.run {
                    guard let self, self.inspectionGeneration == generation else { return }
                    if let match {
                        self.currentOffset = match.byteRange.lowerBound
                        self.selectedSearchRange = match.byteRange
                        let foundStatus = String(localized: "Match at byte \(match.byteRange.lowerBound)", comment: "Lister status with the byte offset of a found match.")
                        self.fileInfo.stringValue = wrapped
                            ? String(localized: "Search wrapped to the beginning or end of the file. \(foundStatus)", comment: "Lister status when a search wraps around the file to a match.")
                            : foundStatus
                        self.loadPage(at: match.byteRange.lowerBound, selecting: match.byteRange)
                    } else {
                        self.fileInfo.stringValue = String(localized: "No matches found.", comment: "Lister status when a search finds no matches.")
                        NSSound.beep()
                    }
                    self.hashProgress.stopAnimation(nil)
                    self.findTask = nil
                }
            } catch {
                await MainActor.run {
                    guard let self, self.inspectionGeneration == generation else { return }
                    self.hashProgress.stopAnimation(nil)
                    self.fileInfo.stringValue = Task.isCancelled
                        ? String(localized: "Search cancelled.", comment: "Lister status when the current search is cancelled.")
                        : String(localized: "Search failed: \(error.localizedDescription)", comment: "Lister status when searching fails.")
                    self.findTask = nil
                }
            }
        }
    }

    private func focusInspectorContent() {
        switch modeChoice.selectedSegment {
        case 0: window?.makeFirstResponder(textView)
        case 1: window?.makeFirstResponder(hexTable)
        default: break
        }
    }

    private func loadPage(at offset: UInt64, selecting matchRange: Range<UInt64>? = nil) {
        focusInspectorContent()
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
                        self.selectedSearchRange = matchRange
                        let row = Int(offset / 16)
                        if row < self.hexTable.numberOfRows {
                            self.hexTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                            self.hexTable.scrollRowToVisible(row)
                        }
                    }
                } else {
                    let reader = try PagedFileReader(url: url)
                    let data = try reader.readPage(at: offset)
                    let decoded = PagedFileReader.decode(data, encoding: encoding)
                    let selectionText: String?
                    if let matchRange, matchRange.lowerBound >= offset {
                        let relativeStart = Int(matchRange.lowerBound - offset)
                        let length = Int(matchRange.upperBound - matchRange.lowerBound)
                        if relativeStart + length <= data.count {
                            selectionText = PagedFileReader.decode(Data(data[relativeStart..<(relativeStart + length)]), encoding: decoded.encoding).text
                        } else { selectionText = nil }
                    } else { selectionText = nil }
                    await MainActor.run {
                        guard let self, self.inspectionGeneration == generation else { return }
                        self.currentOffset = offset
                        self.selectedSearchRange = matchRange
                        self.textView.string = decoded.text
                        if let selectionText {
                            let selection = NSRange(location: 0, length: selectionText.utf16.count)
                            self.textView.setSelectedRange(selection)
                            self.textView.scrollRangeToVisible(selection)
                        }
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
        startHashWork(status: String(localized: "Computing SHA-256…", comment: "Lister status while computing a SHA-256 checksum."))
        let generation = checksumGeneration
        let url = self.url
        let task = Task.detached(priority: .utility) { try Checksums.sha256(of: url) }
        checksumTask = task
        Task { @MainActor [weak self] in
            do {
                let result = try await task.value
                guard let self, self.checksumGeneration == generation else { return }
                self.checksumResult = result
                self.digestStatus.stringValue = String(localized: "SHA-256: \(result.sha256.lowercased()) · \(result.bytesRead) bytes read", comment: "Lister checksum result with digest and number of bytes read.")
                self.finishHashWork()
            } catch {
                guard let self, self.checksumGeneration == generation else { return }
                self.digestStatus.stringValue = String(localized: "SHA-256 failed: \(error.localizedDescription)", comment: "Lister checksum error status with its reason.")
                self.finishHashWork()
            }
        }
    }

    @objc private func verifyHash(_ sender: Any?) {
        guard inspection != nil, checksumTask == nil, verificationTask == nil else { return }
        startHashWork(status: String(localized: "Verifying SHA-256…", comment: "Lister status while verifying a SHA-256 checksum."))
        let url = self.url
        let generation = checksumGeneration
        let expected = expectedHashField.stringValue
        let task = Task.detached(priority: .utility) { try Checksums.verify(url, expectedSHA256: expected) }
        verificationTask = task
        Task { @MainActor [weak self] in
            do {
                let matches = try await task.value
                guard let self, self.checksumGeneration == generation else { return }
                let result = matches
                    ? String(localized: "SHA-256 matches the expected digest.", comment: "Checksum verification result when the expected digest matches.")
                    : String(localized: "SHA-256 does not match the expected digest.", comment: "Checksum verification result when the expected digest does not match.")
                let computed = self.checksumResult.map { String(localized: " Last computed: \($0.sha256.lowercased()) (\($0.bytesRead) bytes).", comment: "Optional checksum result appended to verification status.") } ?? ""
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
