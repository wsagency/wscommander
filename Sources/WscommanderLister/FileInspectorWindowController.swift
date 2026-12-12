import AppKit
import QuickLookUI
import WebKit
import WscommanderCore
import WscommanderViewerUI

private extension ListerFormat {
    var listerTitle: String {
        switch self {
        case .text: String(localized: "Text", comment: "Lister display mode for text.")
        case .hex: String(localized: "Hex", comment: "Lister display mode for hexadecimal bytes.")
        case .image: String(localized: "Image", comment: "Lister display mode for images.")
        case .preview: String(localized: "Preview", comment: "Lister display mode using Quick Look.")
        case .web: String(localized: "Web", comment: "Lister display mode for HTML pages.")
        case .markdown: String(localized: "Markdown", comment: "Lister display mode for rendered Markdown.")
        }
    }
}

/// The host resolves shortcuts and identifies client-driven commands in the invoking turn.
@MainActor
public protocol ListerCommandRouting: AnyObject {
    var isInvokingForAutomation: Bool { get }
    func routeListerKey(_ event: NSEvent) -> Bool
}

@MainActor
public final class FileInspectorWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, WKNavigationDelegate {
    private static let formats: [ListerFormat] = [.text, .hex, .image, .preview, .web, .markdown]

    private let commandDispatcher: any ListerCommandRouting
    private var url: URL
    private var orderedFileURLs: [URL]
    private var siblingIndex: Int
    private let modeChoice = NSSegmentedControl(labels: FileInspectorWindowController.formats.map(\.listerTitle),
                                                trackingMode: .selectOne, target: nil, action: nil)
    private let prefixChoice = NSPopUpButton()
    private let fallbackChoice = NSPopUpButton()
    private let fileInfo = NSTextField(wrappingLabelWithString: String(localized: "Reading a bounded file prefix…", comment: "Lister status while reading the start of a file."))
    private let textView = NSTextView()
    private let markdownView = NativeMarkdownPreview.makeTextView()
    private let expectedHashField = NSTextField()
    private let computeButton = NSButton(title: String(localized: "Compute SHA-256", comment: "Button to compute the selected file's SHA-256 checksum."), target: nil, action: nil)
    private let verifyButton = NSButton(title: String(localized: "Verify", comment: "Button to verify a checksum."), target: nil, action: nil)
    private let digestStatus = NSTextField(wrappingLabelWithString: String(localized: "SHA-256 has not been computed.", comment: "Initial status before computing a checksum."))
    private let hashProgress = NSProgressIndicator()
    private let imageView = ListerImageView()
    private let viewport = NSView()
    private let contentScroll = ListerContentScrollView()
    private var quickLookView: QLPreviewView?
    private var webView: WKWebView?
    private var webNavigation: WKNavigation?
    private let hexTable = ListerHexTableView()
    private var inspection: ListerFile?
    private var pagedReader: PagedFileReader? { inspection?.reader }
    private let prefersText: ((URL) -> Bool)?
    private var initialFormat: ListerFormat?
    private var manualFormat: ListerFormat?
    private var explicitFormat: ListerFormat? { manualFormat ?? initialFormat }
    private var onAutomaticRenderFailure: ((URL) -> Bool)?
    private var reportingAutomaticFailure = false
    private var inspectionTask: Task<Void, Never>?
    private var renderTask: Task<Void, Never>?
    private var markdownImageTask: Task<Void, Never>?
    private var checksumTask: Task<ChecksumResult, Error>?
    private var verificationTask: Task<Bool, Error>?
    private var inspectionGeneration = UUID()
    private var renderGeneration = UUID()
    private var findGeneration = UUID()
    private var pageGeneration = UUID()
    private var hexCopyGeneration = UUID()
    private var checksumGeneration = UUID()
    private var checksumResult: ChecksumResult?
    private var lastRenderedMarkdown: AttributedString?
    private var fileSummary = ""
    private var currentOffset: UInt64 = 0
    private var wordWrap = true
    private var fontSize: CGFloat = 12
    private var markdownImagePolicy: MarkdownImagePolicy
    private var syntaxHighlightingEnabled: Bool
    private var searchText = ""
    private var caseSensitive = false
    private var wholeWords = false
    private var regularExpression = false
    private var hexSearch = false
    private var findTask: Task<Void, Never>?
    private var selectedSearchRange: Range<UInt64>?
    /// The file that is shown was chosen, or read again, by an automation client (`run_command`
    /// with Next File, Previous File, or Reload). It is then shown by this process alone: as
    /// text, hex, an image, or Markdown, never by WebKit or Quick Look, which run a page's scripts or
    /// request what it refers to. This holds until the user opens a file, moves to one, or
    /// chooses Web or Preview: those are the user's decisions.
    public private(set) var showsAutomationChosenFile = false
    private var displayedFormat: ListerFormat? {
        Self.formats.indices.contains(modeChoice.selectedSegment) ? Self.formats[modeChoice.selectedSegment] : nil
    }
    private var automationIsChoosingFile: Bool {
        commandDispatcher.isInvokingForAutomation || ViewChangeTurn.origin(ofPendingWork: .user) == .automation
    }
    public var isImageMode: Bool { displayedFormat == .image }
    public var canAdjustInspectorFont: Bool { displayedFormat == .text || displayedFormat == .hex }

    /// An initial format can force Text or Hex for this file. In automatic mode, returning true
    /// from the failure callback hands fallback to the caller and dismisses this inspection.
    public init(url: URL, orderedFileURLs: [URL] = [], commandDispatcher: any ListerCommandRouting,
                wordWrap: Bool = true, fontSize: CGFloat = 12,
                markdownImagePolicy: MarkdownImagePolicy = .all,
                syntaxHighlightingEnabled: Bool = true,
                prefersText: ((URL) -> Bool)? = nil,
                initialFormat: ListerFormat? = nil, selectionIsFromAutomation: Bool = false,
                onAutomaticRenderFailure: ((URL) -> Bool)? = nil,
                onViewSettingsChanged: ((Bool, CGFloat) -> Void)? = nil) {
        self.url = url.standardizedFileURL
        self.commandDispatcher = commandDispatcher
        self.prefersText = prefersText
        self.wordWrap = wordWrap
        self.fontSize = max(6, min(48, fontSize))
        self.markdownImagePolicy = markdownImagePolicy
        self.syntaxHighlightingEnabled = syntaxHighlightingEnabled
        self.onViewSettingsChanged = onViewSettingsChanged
        self.orderedFileURLs = orderedFileURLs.map(\.standardizedFileURL)
        if let index = self.orderedFileURLs.firstIndex(of: self.url) { siblingIndex = index }
        else { self.orderedFileURLs.insert(self.url, at: 0); siblingIndex = 0 }
        let window = ListerWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = String(localized: "File Inspector", comment: "Lister window title.")
        window.minSize = NSSize(width: 680, height: 460)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.onKeyDown = { [weak self] event in
            if event.type == .keyDown, event.keyCode == 53, let self, self.findTask != nil {
                self.cancelFind()
                self.fileInfo.stringValue = String(localized: "Search cancelled.", comment: "Lister status when the current search is cancelled.")
                return true
            }
            return self?.commandDispatcher.routeListerKey(event) ?? false
        }
        window.previewClipboardTarget = { [weak self] in self?.focusedClipboardPreview() }
        window.delegate = self
        buildInterface()
        configureRequest(initialFormat, selectionIsFromAutomation: selectionIsFromAutomation,
                         onAutomaticRenderFailure: onAutomaticRenderFailure)
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    public var onWillClose: (() -> Void)?
    public var onViewSettingsChanged: ((Bool, CGFloat) -> Void)?

    public func inspect(_ url: URL, initialFormat: ListerFormat? = nil,
                        selectionIsFromAutomation: Bool = false,
                        onAutomaticRenderFailure: ((URL) -> Bool)? = nil) {
        let standardized = url.standardizedFileURL
        if let index = orderedFileURLs.firstIndex(of: standardized) {
            siblingIndex = index
        } else {
            orderedFileURLs.insert(standardized, at: 0)
            siblingIndex = 0
        }
        // Keep the ordinary focus-existing-window behavior, unless this open replaces an
        // outstanding request or changes its provenance.
        if self.url != standardized || window?.isVisible != true || initialFormat != nil || self.initialFormat != nil
            || onAutomaticRenderFailure != nil || self.onAutomaticRenderFailure != nil
            || selectionIsFromAutomation || showsAutomationChosenFile || automationIsChoosingFile || reportingAutomaticFailure {
            self.url = standardized
            configureRequest(initialFormat, selectionIsFromAutomation: selectionIsFromAutomation,
                             onAutomaticRenderFailure: onAutomaticRenderFailure)
        }
        showWindow(self)
        window?.makeKeyAndOrderFront(self)
    }
    public func inspect(_ url: URL, orderedFileURLs: [URL], initialFormat: ListerFormat? = nil,
                        selectionIsFromAutomation: Bool = false,
                        onAutomaticRenderFailure: ((URL) -> Bool)? = nil) {
        self.orderedFileURLs = orderedFileURLs.map(\.standardizedFileURL)
        inspect(url, initialFormat: initialFormat, selectionIsFromAutomation: selectionIsFromAutomation,
                onAutomaticRenderFailure: onAutomaticRenderFailure)
    }

    private func configureRequest(_ initialFormat: ListerFormat?, selectionIsFromAutomation: Bool,
                                  onAutomaticRenderFailure: ((URL) -> Bool)?) {
        showsAutomationChosenFile = selectionIsFromAutomation || automationIsChoosingFile
        self.initialFormat = initialFormat == .text || initialFormat == .hex ? initialFormat : nil
        if initialFormat == nil, prefersText?(url) == true { self.initialFormat = .text }
        manualFormat = nil
        self.onAutomaticRenderFailure = showsAutomationChosenFile || self.initialFormat != nil ? nil : onAutomaticRenderFailure
        window?.title = String(localized: "File Inspector — \(url.lastPathComponent)", comment: "Lister window title with the current file name.")
        resetHash()
        loadPreview()
    }

    public func windowWillClose(_ notification: Notification) {
        inspectionGeneration = UUID()
        inspectionTask?.cancel()
        inspectionTask = nil
        inspection = nil
        onAutomaticRenderFailure = nil
        clearRenderers()
        resetHash()
        onWillClose?()
    }

    private func buildInterface() {
        selectFormat(.text)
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
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = !wordWrap
        textView.autoresizingMask = [.width]
        textView.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        textView.textContainer?.widthTracksTextView = wordWrap
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.setAccessibilityIdentifier("inspector-text-view")
        textView.setAccessibilityLabel(String(localized: "File text preview", comment: "Accessibility label for the Lister text preview."))
        markdownView.setAccessibilityIdentifier("inspector-markdown-view")
        contentScroll.setAccessibilityIdentifier("inspector-content-scroll")
        contentScroll.autohidesScrollers = true
        contentScroll.frame = viewport.bounds
        contentScroll.autoresizingMask = [.width, .height]
        viewport.addSubview(contentScroll)
        showDocument(textView)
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
        hexTable.copySelection = { [weak self] rows in self?.copyHexRows(rows) }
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
        imageView.setAccessibilityIdentifier("inspector-image-view")

        let modeRow = NSStackView(views: [modeChoice, labeled(String(localized: "Prefix", comment: "Label for the number of bytes read for a preview."), prefixChoice), labeled(String(localized: "UTF-8 first; fallback", comment: "Label for the preferred and fallback text encoding."), fallbackChoice)])
        modeRow.orientation = .horizontal
        modeRow.spacing = 14
        modeRow.alignment = .centerY
        let hashRow = NSStackView(views: [computeButton, expectedHashField, verifyButton, hashProgress])
        hashRow.orientation = .horizontal
        hashRow.spacing = 8
        hashRow.alignment = .centerY
        let stack = NSStackView(views: [modeRow, fileInfo, viewport, hashRow, digestStatus])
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
            viewport.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24),
            computeButton.widthAnchor.constraint(equalToConstant: 142),
            verifyButton.widthAnchor.constraint(equalToConstant: 74),
            hashProgress.widthAnchor.constraint(equalToConstant: 32)
        ])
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

    public override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        if inspection != nil, displayedFormat == .preview, quickLookView?.previewItem == nil { mountQuickLook() }
    }

    private func loadPreview() {
        inspectionTask?.cancel()
        let generation = UUID()
        inspectionGeneration = generation
        inspection = nil
        currentOffset = 0
        selectedSearchRange = nil
        clearRenderers()
        hexTable.reloadData()
        textView.string = ""
        // A Markdown document always uses the native renderer or a raw view, even when it
        // contains inline HTML or a generator would recognize it as another format.
        let isMarkdown = ListerFormatClassifier.isMarkdown(url)
        for (index, format) in Self.formats.enumerated() {
            switch format {
            case .preview, .web: modeChoice.setEnabled(!isMarkdown, forSegment: index)
            case .markdown: modeChoice.setEnabled(isMarkdown, forSegment: index)
            case .text, .hex, .image: break
            }
        }
        selectFormat(explicitFormat ?? .text)
        let limit = prefixChoice.selectedItem?.representedObject as? Int ?? LocalFileInspector.defaultPrefixLimit
        let fallback = selectedEncoding
        let url = self.url
        setFileSummary(String(localized: "Reading at most \(ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file))…", comment: "Lister status while reading a file prefix up to the byte limit."))
        updateHashControls()
        let forceText = initialFormat == .text
        let worker = Task.detached(priority: .userInitiated) {
            try ListerFile(url: url, prefixLimit: limit, fallback: fallback, forceText: forceText)
        }
        inspectionTask = Task { [weak self] in
            let result = await withTaskCancellationHandler {
                await worker.result
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled, self.inspectionGeneration == generation else { return }
            self.inspectionTask = nil
            switch result {
            case .success(let file):
                self.inspection = file
                // Only a deliberate mode change inside the read-only Lister can
                // request a lossy rendering after a binary detection.
                var format = self.manualFormat ?? (self.initialFormat == .hex ? .hex : file.format)
                if file.format == .hex { self.onAutomaticRenderFailure = nil }
                if self.showsAutomationChosenFile { format = ListerFormatClassifier.inertMode(for: format) }
                self.selectFormat(format)
                let size = ByteCountFormatter.string(fromByteCount: Int64(clamping: file.reader.fileSize), countStyle: .file)
                let read = ByteCountFormatter.string(fromByteCount: Int64(file.bytesRead), countStyle: .file)
                self.setFileSummary(file.bytesRead < file.reader.fileSize
                    ? String(localized: "PREFIX TRUNCATED — showing first \(read) of \(size)", comment: "Lister status indicating the file preview prefix was truncated.")
                    : String(localized: "Complete preview — \(size) (\(read) read)", comment: "Lister status with the full file size and number of bytes read."))
                self.updateHashControls()
                self.renderInspection()
            case .failure(let error):
                guard !self.handOffAutomaticFailure() else { return }
                self.setFileSummary(String(localized: "Inspection failed: \(error.localizedDescription)", comment: "Lister error status with the inspection failure reason."))
            }
        }
    }

    private func setFileSummary(_ summary: String) {
        fileSummary = summary
        fileInfo.stringValue = summary
    }

    private func selectFormat(_ format: ListerFormat) {
        if let segment = Self.formats.firstIndex(of: format) { modeChoice.selectedSegment = segment }
    }

    private func clearRenderers() {
        renderGeneration = UUID()
        renderTask?.cancel()
        renderTask = nil
        markdownImageTask?.cancel()
        markdownImageTask = nil
        lastRenderedMarkdown = nil
        NativeMarkdownPreview.cancelRender(in: markdownView)
        pageGeneration = UUID()
        cancelFind()
        webNavigation = nil
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        // close() permanently invalidates a QLPreviewView. Retire it while mounted and
        // create a fresh one if the user returns to Preview or reopens this window.
        quickLookView?.close()
        quickLookView = nil
        webView = nil
        imageView.clear()
        markdownView.string = ""
        showDocument(textView)
    }

    private func showDocument(_ view: NSView, vertical: Bool = true, horizontal: Bool = false) {
        contentScroll.hasVerticalScroller = vertical
        contentScroll.hasHorizontalScroller = horizontal
        guard contentScroll.documentView !== view else { return }
        window?.contentView?.layoutSubtreeIfNeeded()
        view.frame = NSRect(origin: .zero, size: contentScroll.contentSize)
        contentScroll.documentView = view
        contentScroll.contentView.scroll(to: .zero)
        contentScroll.reflectScrolledClipView(contentScroll.contentView)
    }

    /// A handler may synchronously open another file or close this window. In either case
    /// the old render must stop, regardless of the value the handler returned.
    private func handOffAutomaticFailure() -> Bool {
        guard !showsAutomationChosenFile, explicitFormat == nil, let handler = onAutomaticRenderFailure else { return false }
        onAutomaticRenderFailure = nil
        let generation = renderGeneration
        let wasReporting = reportingAutomaticFailure
        reportingAutomaticFailure = true
        defer { reportingAutomaticFailure = wasReporting }
        let handled = handler(url)
        guard renderGeneration == generation else { return true }
        if handled { closeInspector() }
        return handled
    }

    private func renderInspection() {
        guard let file = inspection, let format = displayedFormat else { return }
        clearRenderers()
        fileInfo.stringValue = fileSummary
        switch format {
        case .text:
            currentOffset = 0
            selectedSearchRange = nil
            onAutomaticRenderFailure = nil
            showDocument(textView, horizontal: !wordWrap)
            applyTextContent(file.text)
            fileInfo.stringValue += " · \(file.encoding.displayName)"
        case .hex:
            if !file.decodesAsText {
                fileInfo.stringValue = String(localized: "Binary content detected — showing Hex view") + " · " + fileSummary
            }
            showHex()
        case .image:
            showDocument(imageView, vertical: false)
            renderImage(from: file.reader)
        case .markdown:
            showDocument(markdownView)
            renderMarkdown(from: file.reader, fallback: selectedEncoding)
        case .preview:
            if !showsAutomationChosenFile { mountQuickLook() }
        case .web:
            if !showsAutomationChosenFile { mountWeb() }
        }
    }

    private func showHex() {
        showDocument(hexTable, horizontal: true)
        hexTable.reloadData()
    }

    private func renderImage(from reader: PagedFileReader) {
        let generation = renderGeneration
        renderTask = Task { [weak self] in
            let result: Result<ListerDecodedImage, Error>
            do { result = .success(try await ListerImageDecoder.shared.decode(reader)) }
            catch { result = .failure(error) }
            guard let self, !Task.isCancelled, self.renderGeneration == generation else { return }
            self.renderTask = nil
            switch result {
            case .success(let decoded):
                self.onAutomaticRenderFailure = nil
                self.imageView.display(decoded, in: self.contentScroll.contentSize)
                self.fileInfo.stringValue = self.fileSummary + String(localized: " · Image \(decoded.width) × \(decoded.height)", comment: "Inspector file summary suffix with image pixel dimensions.")
            case .failure(let error):
                if self.explicitFormat == nil, self.url.pathExtension.lowercased() == "svg",
                   let file = self.inspection, file.decodesAsText, file.text.prefix(4096).contains("<svg") {
                    self.selectFormat(self.showsAutomationChosenFile ? .text : .preview)
                    self.renderInspection()
                    return
                }
                guard !self.handOffAutomaticFailure() else { return }
                let reason = (error as? ListerImageDecoder.DecodeError)?.errorDescription
                    ?? String(localized: "Unable to decode image.", comment: "Status for an unreadable or unsupported raster image.")
                self.fileInfo.stringValue = self.fileSummary + " · " + reason
            }
        }
    }

    private func renderMarkdown(from reader: PagedFileReader, fallback: InspectorTextEncoding?) {
        let generation = renderGeneration
        let worker = Task.detached(priority: .userInitiated) {
            guard reader.fileSize <= NativeMarkdownPreview.maximumBytes else { throw NativeMarkdownPreview.PreviewError.tooLarge }
            let data = try reader.read(offset: 0, count: Int(reader.fileSize))
            guard data.count == reader.fileSize else { throw NativeMarkdownPreview.PreviewError.cannotRender }
            let encoding = ListerFile.preferredEncoding(for: data, fallback: fallback)
            let source = try TextDocumentCodec.decode(data, encoding: encoding).text
            return try await NativeMarkdownPreview.shared.parse(source)
        }
        renderTask = Task { [weak self] in
            let result = await withTaskCancellationHandler {
                await worker.result
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled, self.renderGeneration == generation else { return }
            self.renderTask = nil
            switch result {
            case .success(let parsed):
                self.onAutomaticRenderFailure = nil
                self.lastRenderedMarkdown = parsed
                let effectivePolicy: MarkdownImagePolicy = self.showsAutomationChosenFile ? .none : self.markdownImagePolicy
                self.markdownImageTask = NativeMarkdownPreview.render(
                    parsed,
                    in: self.markdownView,
                    fontSize: self.fontSize,
                    documentURL: self.url,
                    imagePolicy: effectivePolicy,
                    syntaxHighlighting: self.syntaxHighlightingEnabled
                )
                let size = ByteCountFormatter.string(fromByteCount: Int64(reader.fileSize), countStyle: .file)
                self.fileInfo.stringValue = String(localized: "Complete preview — \(size) (\(size) read)", comment: "Lister status with the full file size and number of bytes read.")
            case .failure(let error):
                guard !self.handOffAutomaticFailure() else { return }
                let reason = (error as? NativeMarkdownPreview.PreviewError)?.errorDescription
                    ?? NativeMarkdownPreview.PreviewError.cannotRender.localizedDescription
                if self.explicitFormat == nil {
                    self.selectFormat(self.inspection?.decodesAsText == true ? .text : .hex)
                    self.renderInspection()
                } else { self.markdownView.string = reason }
                self.fileInfo.stringValue = self.fileSummary + " · " + reason
            }
        }
    }

    private func mountQuickLook() {
        guard !showsAutomationChosenFile, let window, window.isVisible else { return }
        let view: QLPreviewView
        if let mountedView = quickLookView {
            view = mountedView
        } else {
            guard let newView = QLPreviewView(frame: NSRect(origin: .zero, size: contentScroll.contentSize), style: .normal) else {
                let fallback: ListerFormat = inspection?.decodesAsText == true ? .text : .hex
                showRendererFailure(String(localized: "Quick Look is unavailable for this system.", comment: "Message shown when Quick Look is unavailable."), fallback: fallback)
                return
            }
            view = newView
            quickLookView = view
            view.shouldCloseWithWindow = false
            view.autoresizingMask = [.width, .height]
            showDocument(view, vertical: false)
        }
        guard view.previewItem == nil else { return }
        renderTask?.cancel()
        let generation = renderGeneration
        let url = self.url
        renderTask = Task { [weak self, weak view] in
            guard let self, let view, !Task.isCancelled, self.renderGeneration == generation,
                  view === self.quickLookView, self.window?.isVisible == true, view.window === self.window else { return }
            self.renderTask = nil
            // Setting a new item starts the asynchronous load. refreshPreviewItem is only
            // for changes to the item the view already holds.
            view.previewItem = FileURLPreviewItem(url: url)
            self.onAutomaticRenderFailure = nil
        }
    }

    private func mountWeb() {
        let view = WKWebView()
        webView = view
        view.navigationDelegate = self
        view.autoresizingMask = [.width, .height]
        view.setAccessibilityIdentifier("inspector-web-view")
        view.setAccessibilityLabel(String(localized: "HTML file preview", comment: "Accessibility label for the Lister HTML preview."))
        showDocument(view, vertical: false)
        webNavigation = view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        if webNavigation == nil { webPreviewFailed() }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView, let navigation, navigation === webNavigation else { return }
        webNavigation = nil
        onAutomaticRenderFailure = nil
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView, let navigation, navigation === webNavigation else { return }
        webPreviewFailed()
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        webPreviewFailed()
    }

    private func webPreviewFailed() {
        showRendererFailure(String(localized: "The HTML preview could not be loaded.", comment: "Status when the Web view cannot show the selected HTML file."), fallback: .text)
    }

    private func showRendererFailure(_ reason: String, fallback: ListerFormat) {
        guard !handOffAutomaticFailure() else { return }
        if explicitFormat == nil {
            selectFormat(fallback)
            renderInspection()
        } else {
            clearRenderers()
            textView.string = reason
        }
        fileInfo.stringValue = fileSummary + " · " + reason
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        guard tableView === hexTable, let size = pagedReader?.fileSize else { return 0 }
        return Int((size + 15) / 16)
    }

    private func focusedClipboardPreview() -> NSResponder? {
        guard let responder = window?.firstResponder as? NSView else { return nil }
        if responder === hexTable { return hexTable }
        if let webView, responder === webView || responder.isDescendant(of: webView) { return webView }
        return nil
    }

    private func copyHexRows(_ rows: IndexSet) {
        guard let reader = pagedReader else { return }
        let generation = renderGeneration
        let request = UUID()
        hexCopyGeneration = request
        let changeCount = NSPasteboard.general.changeCount
        Task.detached(priority: .userInitiated) { [weak self] in
            var lines: [String] = []
            for range in rows.rangeView {
                let offset = UInt64(range.lowerBound) * 16
                guard let data = try? reader.read(offset: offset, count: range.count * 16) else { return }
                for index in stride(from: 0, to: data.count, by: 16) {
                    let bytes = Data(data.dropFirst(index).prefix(16))
                    lines.append(PagedFileReader.formatHexRow(bytes, offset: offset + UInt64(index)))
                }
            }
            guard !lines.isEmpty else { return }
            let text = lines.joined(separator: "\n")
            await MainActor.run {
                let pasteboard = NSPasteboard.general
                guard let self, self.renderGeneration == generation, self.hexCopyGeneration == request,
                      self.window?.isVisible == true, pasteboard.changeCount == changeCount else { return }
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            }
        }
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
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
    private func setImageZoom(_ zoom: CGFloat?) {
        guard isImageMode, contentScroll.documentView === imageView else { return }
        imageView.zoom = zoom
        contentScroll.hasHorizontalScroller = zoom != nil
        contentScroll.hasVerticalScroller = zoom != nil
        imageView.layout(toFit: contentScroll.contentSize)
        if zoom == nil {
            contentScroll.contentView.scroll(to: .zero)
            contentScroll.reflectScrolledClipView(contentScroll.contentView)
        }
    }

    @objc private func modeChanged(_ sender: Any?) {
        if let displayedFormat { setInspectorMode(displayedFormat) }
    }
    @objc private func prefixChanged(_ sender: Any?) { reloadPreviewOptions() }
    @objc private func fallbackChanged(_ sender: Any?) { reloadPreviewOptions() }
    private func reloadPreviewOptions() {
        onAutomaticRenderFailure = nil
        loadPreview()
    }
    public func closeInspector() { close() }
    public func moveToNextFile() { moveSibling(1) }
    public func moveToPreviousFile() { moveSibling(-1) }
    public func toggleInspectorWordWrap() {
        wordWrap.toggle()
        textView.textContainer?.widthTracksTextView = wordWrap
        textView.isHorizontallyResizable = !wordWrap
        textView.textContainer?.containerSize = NSSize(width: wordWrap ? contentScroll.contentSize.width : CGFloat.greatestFiniteMagnitude,
                                                      height: CGFloat.greatestFiniteMagnitude)
        if contentScroll.documentView === textView { contentScroll.hasHorizontalScroller = !wordWrap }
        onViewSettingsChanged?(wordWrap, fontSize)
    }
    public func showInspectorFind() { promptFind() }
    public func performInspectorSearch(_ query: String, mode: InspectorSearchMode = .text, backwards: Bool = false) {
        searchText = query
        hexSearch = mode == .hexadecimal
        caseSensitive = true
        wholeWords = false
        regularExpression = false
        runFind(from: backwards ? currentOffset : currentOffset, backwards: backwards)
    }
    public func navigateInspector(toOffset input: String) -> Bool {
        let raw = input.lowercased().hasPrefix("offset:") ? String(input.dropFirst(7)) : input
        let isHex = raw.lowercased().hasPrefix("0x")
        let digits = isHex ? String(raw.dropFirst(2)) : raw
        guard let offset = UInt64(digits, radix: isHex ? 16 : 10) else { return false }
        if !canAdjustInspectorFont { setInspectorMode(.text) }
        currentOffset = navigationOffset(offset)
        selectedSearchRange = nil
        fileInfo.stringValue = String(localized: "Byte offset \(currentOffset)", comment: "Lister status after navigating to a byte offset.")
        loadPage(at: currentOffset)
        return true
    }
    public func findNextInInspector(backwards: Bool = false) {
        runFind(from: backwards ? currentOffset : currentOffset &+ 1, backwards: backwards)
    }
    public func showInspectorGoToOffset() { promptGoTo() }
    public func setInspectorMode(_ format: ListerFormat) {
        guard let index = Self.formats.firstIndex(of: format), modeChoice.isEnabled(forSegment: index) else { return }
        if format == .preview || format == .web {
            guard !automationIsChoosingFile else { return }
            showsAutomationChosenFile = false
        }
        manualFormat = format
        onAutomaticRenderFailure = nil
        modeChoice.selectedSegment = index
        renderInspection()
        focusInspectorContent()
    }
    public func showImageActualSize() { setImageZoom(1) }
    public func fitInspectorImage() { setImageZoom(nil) }
    public func zoomInspectorImage(by delta: CGFloat) {
        guard let fit = imageView.fitScale(in: contentScroll.contentSize) else { return }
        let current = imageView.zoom ?? fit
        setImageZoom(max(min(0.1, fit), min(max(8, fit), current * (1 + delta))))
    }
    public func changeInspectorFontSize(by delta: CGFloat) {
        fontSize = max(6, min(48, fontSize + delta))
        applyInspectorFontSize()
    }
    public func resetInspectorFontSize() {
        fontSize = 12
        applyInspectorFontSize()
    }
    public func applyViewerSettings(markdownImagePolicy: MarkdownImagePolicy, syntaxHighlightingEnabled: Bool) {
        let imagePolicyChanged = self.markdownImagePolicy != markdownImagePolicy
        let syntaxChanged = self.syntaxHighlightingEnabled != syntaxHighlightingEnabled
        self.markdownImagePolicy = markdownImagePolicy
        self.syntaxHighlightingEnabled = syntaxHighlightingEnabled
        if displayedFormat == .text, syntaxChanged {
            let selection = textView.selectedRange()
            applyTextContent(textView.string, preservingSelection: selection)
        } else if displayedFormat == .markdown, (imagePolicyChanged || syntaxChanged), let parsed = lastRenderedMarkdown {
            markdownImageTask?.cancel()
            let effectivePolicy: MarkdownImagePolicy = showsAutomationChosenFile ? .none : markdownImagePolicy
            markdownImageTask = NativeMarkdownPreview.render(
                parsed,
                in: markdownView,
                fontSize: fontSize,
                documentURL: url,
                imagePolicy: effectivePolicy,
                syntaxHighlighting: syntaxHighlightingEnabled
            )
        }
    }
    private func applyInspectorFontSize() {
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        textView.font = font
        if let storage = textView.textStorage, storage.length > 0 {
            storage.addAttribute(.font, value: font, range: NSRange(location: 0, length: storage.length))
        }
        hexTable.reloadData()
        if displayedFormat == .markdown, let parsed = lastRenderedMarkdown {
            markdownImageTask?.cancel()
            let effectivePolicy: MarkdownImagePolicy = showsAutomationChosenFile ? .none : markdownImagePolicy
            markdownImageTask = NativeMarkdownPreview.render(
                parsed,
                in: markdownView,
                fontSize: fontSize,
                documentURL: url,
                imagePolicy: effectivePolicy,
                syntaxHighlighting: syntaxHighlightingEnabled
            )
        }
        onViewSettingsChanged?(wordWrap, fontSize)
    }
    private func applyTextContent(_ text: String, preservingSelection: NSRange? = nil) {
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let language: SyntaxLanguage? = (syntaxHighlightingEnabled && inspection?.decodesAsText == true)
            ? SyntaxHighlighter.detect(for: url, textPrefix: String(text.prefix(512)))
            : nil
        let attributed = SyntaxHighlightStyler.attributedString(for: text, language: language, font: font)
        textView.textStorage?.setAttributedString(attributed)
        if let preservingSelection {
            let maxLength = (textView.string as NSString).length
            let loc = min(preservingSelection.location, maxLength)
            let len = min(preservingSelection.length, max(0, maxLength - loc))
            textView.setSelectedRange(NSRange(location: loc, length: len))
        }
    }
    public func reloadInspectorFile() {
        // A client's reload reads the file as it is now, which may no longer be what the user opened.
        if automationIsChoosingFile {
            showsAutomationChosenFile = true
            manualFormat = nil
        }
        resetHash()
        reloadPreviewOptions()
    }
    private var pageSize: Int {
        displayedFormat == .text ? (inspection?.prefixLimit ?? PagedFileReader.defaultPageSize) : PagedFileReader.defaultPageSize
    }

    private func navigationOffset(_ requested: UInt64) -> UInt64 {
        guard let size = pagedReader?.fileSize, requested >= size else { return requested }
        guard size > 0 else { return 0 }
        return (size - 1) / UInt64(pageSize) * UInt64(pageSize)
    }

    // Keep the nominal offset for symmetric page steps. The reader aligns both
    // endpoints to complete scalars, including a split at the initial prefix.
    public func loadNextInspectorPage() {
        guard let reader = pagedReader, currentOffset < reader.fileSize,
              reader.fileSize - currentOffset > UInt64(pageSize) else { return }
        loadPage(at: currentOffset + UInt64(pageSize))
    }
    public func loadPreviousInspectorPage() {
        guard currentOffset > 0 else { return }
        loadPage(at: currentOffset - min(currentOffset, UInt64(pageSize)))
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
        field.widthAnchor.constraint(equalToConstant: 280).isActive = true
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
        options.alignment = .leading
        options.spacing = 6
        options.layoutSubtreeIfNeeded()
        let fit = options.fittingSize
        options.frame = NSRect(x: 0, y: 0, width: max(280, ceil(fit.width)), height: ceil(fit.height))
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
        let isHexMode = displayedFormat == .hex
        let alert = NSAlert()
        alert.messageText = isHexMode
            ? String(localized: "Go to Offset", comment: "Go to byte offset alert title in the Lister.")
            : String(localized: "Go to Line", comment: "Go to line alert title in the Lister.")
        let field = NSTextField(string: "")
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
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
        if !canAdjustInspectorFont { setInspectorMode(.text) }
        let generation = UUID()
        pageGeneration = generation
        guard let reader = pagedReader else { return }
        let encoding = inspection?.encoding
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let target = UInt64(raw).flatMap { $0 > 0 ? $0 : nil }
                let offset = try target.map { try reader.offset(forLine: $0, encoding: encoding) }
                await MainActor.run {
                    guard let self, self.pageGeneration == generation else { return }
                    guard let offset else {
                        self.fileInfo.stringValue = String(localized: "Invalid line number or byte offset.", comment: "Lister status for invalid Go To input.")
                        return
                    }
                    self.currentOffset = self.navigationOffset(offset)
                    self.selectedSearchRange = nil
                    self.loadPage(at: self.currentOffset)
                }
            } catch {
                await MainActor.run {
                    guard let self, self.pageGeneration == generation else { return }
                    self.fileInfo.stringValue = String(localized: "Navigation failed: \(error.localizedDescription)", comment: "Lister status when Go To navigation fails.")
                }
            }
        }
    }

    private func cancelFind() {
        findGeneration = UUID()
        guard let findTask else { return }
        findTask.cancel()
        self.findTask = nil
        if checksumTask == nil, verificationTask == nil { hashProgress.stopAnimation(nil) }
    }

    private func runFind(from offset: UInt64, backwards: Bool = false) {
        if !canAdjustInspectorFont { setInspectorMode(hexSearch ? .hex : .text) }
        guard let reader = pagedReader else { return }
        cancelFind()
        let query = searchText
        let mode: InspectorSearchMode = hexSearch ? .hexadecimal : .text
        let sensitive = caseSensitive
        let words = wholeWords
        let regex = regularExpression
        let encoding = inspection?.encoding ?? selectedEncoding
        let backwardsSearch = backwards
        let generation = findGeneration
        fileInfo.stringValue = String(localized: "Searching…", comment: "Lister status while searching file contents.")
        hashProgress.isIndeterminate = false
        hashProgress.doubleValue = 0
        hashProgress.startAnimation(nil)
        findTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let searchOffset = backwardsSearch && offset == 0 ? reader.fileSize : offset
                let options = InspectorSearchOptions(mode: mode, encoding: encoding, caseSensitive: sensitive,
                                                     wholeWords: words, regularExpression: regex)
                let progress: @Sendable (Double) -> Void = { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.findGeneration == generation, self.findTask != nil else { return }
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
                    guard let self, self.findGeneration == generation else { return }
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
                    guard let self, self.findGeneration == generation else { return }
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
        switch displayedFormat {
        case .text: window?.makeFirstResponder(textView)
        case .hex: window?.makeFirstResponder(hexTable)
        case .markdown: window?.makeFirstResponder(markdownView)
        default: break
        }
    }

    private func loadPage(at offset: UInt64, selecting matchRange: Range<UInt64>? = nil) {
        guard canAdjustInspectorFont, let reader = pagedReader else { return }
        focusInspectorContent()
        let generation = UUID()
        pageGeneration = generation
        let encoding = inspection?.encoding
        let hex = displayedFormat == .hex
        let pageSize = self.pageSize
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                if hex {
                    await MainActor.run {
                        guard let self, self.pageGeneration == generation else { return }
                        self.currentOffset = offset
                        self.selectedSearchRange = matchRange
                        let row = Int(offset / 16)
                        if row < self.hexTable.numberOfRows {
                            self.hexTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                            self.hexTable.scrollRowToVisible(row)
                        }
                    }
                } else {
                    let page = try reader.readTextPage(at: offset, pageSize: pageSize, encoding: encoding)
                    let decoded = PagedFileReader.decode(page.data, encoding: encoding, atFileStart: page.offset == 0)
                    let selection: NSRange?
                    if let matchRange, matchRange.lowerBound >= page.offset,
                       matchRange.upperBound - page.offset <= page.data.count {
                        let start = Int(matchRange.lowerBound - page.offset)
                        let end = Int(matchRange.upperBound - page.offset)
                        let before = PagedFileReader.decode(page.data.prefix(start), encoding: decoded.encoding,
                                                            atFileStart: page.offset == 0).text
                        let match = PagedFileReader.decode(page.data[start..<end], encoding: decoded.encoding,
                                                           atFileStart: matchRange.lowerBound == 0).text
                        selection = NSRange(location: before.utf16.count, length: match.utf16.count)
                    } else { selection = nil }
                    await MainActor.run {
                        guard let self, self.pageGeneration == generation else { return }
                        self.currentOffset = offset
                        self.selectedSearchRange = matchRange
                        let pageText = decoded.text.replacingOccurrences(of: "\0", with: "\u{FFFD}")
                        self.applyTextContent(pageText)
                        let range = selection.flatMap { NSMaxRange($0) <= pageText.utf16.count ? $0 : nil }
                            ?? NSRange(location: 0, length: 0)
                        self.textView.setSelectedRange(range)
                        self.textView.scrollRangeToVisible(range)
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
        hashProgress.isIndeterminate = true
        hashProgress.startAnimation(nil)
        digestStatus.stringValue = message
    }

    private func finishHashWork() {
        checksumTask = nil
        verificationTask = nil
        hashProgress.stopAnimation(nil)
        updateHashControls()
    }

    private func resetHash() {
        checksumGeneration = UUID()
        checksumTask?.cancel()
        verificationTask?.cancel()
        checksumResult = nil
        finishHashWork()
        digestStatus.stringValue = String(localized: "SHA-256 has not been computed.", comment: "Initial status before computing a checksum.")
    }

    private func updateHashControls() {
        let enabled = inspection != nil && checksumTask == nil && verificationTask == nil
        computeButton.isEnabled = enabled
        verifyButton.isEnabled = enabled
    }
}

private struct ListerFile: Sendable {
    let reader: PagedFileReader
    let format: ListerFormat
    let bytesRead: UInt64
    let prefixLimit: Int
    let text: String
    let encoding: InspectorTextEncoding
    let decodesAsText: Bool

    init(url: URL, prefixLimit: Int, fallback: InspectorTextEncoding?, forceText: Bool) throws {
        try Task.checkCancellation()
        reader = try PagedFileReader(url: url)
        self.prefixLimit = prefixLimit
        let data = try reader.readTextPage(at: 0, pageSize: prefixLimit).data
        bytesRead = UInt64(data.count)
        let result = ListerFormatClassifier.classify(url, prefix: data, forceText: forceText,
                                                      encoding: Self.preferredEncoding(for: data, fallback: fallback))
        format = result.mode
        decodesAsText = result.text != nil
        encoding = result.encoding ?? .utf8
        // Text mode remains available as an explicit, read-only escape hatch.
        text = result.text ?? String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\0", with: "�")
    }

    static func preferredEncoding(for data: Data, fallback: InspectorTextEncoding?) -> InspectorTextEncoding? {
        if PagedFileReader.utf16Encoding(in: data) != nil || data.starts(with: [0xef, 0xbb, 0xbf]) { return nil }
        if !data.prefix(128).contains(0), String(data: data, encoding: .utf8) != nil { return .utf8 }
        return fallback
    }
}

@MainActor
package final class ListerWindow: NSWindow {
    var onKeyDown: ((NSEvent) -> Bool)?
    package var previewClipboardTarget: (() -> NSResponder?)?

    package override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown?(event) == true { return }
        super.sendEvent(event)
    }

    package override func keyDown(with event: NSEvent) { super.keyDown(with: event) }
}

@MainActor
package final class ListerHexTableView: NSTableView {
    // A selected row represents 16 bytes. Limit clipboard reads even after Select All on a large file.
    package var canCopyRows: Bool { (1...4_096).contains(numberOfSelectedRows) }
    var copySelection: ((IndexSet) -> Void)?

    @objc func copy(_ sender: Any?) {
        guard canCopyRows else { return }
        copySelection?(selectedRowIndexes)
    }
}

private final class FileURLPreviewItem: NSObject, QLPreviewItem {
    let previewItemURL: URL?
    let previewItemTitle: String?

    init(url: URL) {
        previewItemURL = url
        previewItemTitle = url.lastPathComponent
    }
}
