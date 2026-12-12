import AppKit
import WscommanderCore
import WscommanderViewerUI

/// Owns the built-in editor windows: one per file. Editors are tracked by identity and looked up by
/// their current resolved file URL, so Save As never drops an editor from unsaved-change review.
@MainActor
public final class TextEditorCoordinator {
    public struct Actions {
        let fontSize: () -> CGFloat
        let wordWrap: () -> Bool
        let markdownImagePolicy: () -> MarkdownImagePolicy
        let syntaxHighlightingEnabled: () -> Bool
        let externalEditorConfigured: () -> Bool
        let viewInLister: (URL, _ hex: Bool) -> Void
        let openExternally: (URL) -> Void
        let openWithDefaultApplication: (URL) -> Void
        let performTextKeyEquivalent: (NSWindow?, NSEvent) -> Bool

        public init(fontSize: @escaping () -> CGFloat, wordWrap: @escaping () -> Bool,
                    markdownImagePolicy: @escaping () -> MarkdownImagePolicy = { .all },
                    syntaxHighlightingEnabled: @escaping () -> Bool = { true },
                    externalEditorConfigured: @escaping () -> Bool,
                    viewInLister: @escaping (URL, Bool) -> Void,
                    openExternally: @escaping (URL) -> Void,
                    openWithDefaultApplication: @escaping (URL) -> Void,
                    performTextKeyEquivalent: @escaping (NSWindow?, NSEvent) -> Bool = { _, _ in false }) {
            self.fontSize = fontSize
            self.wordWrap = wordWrap
            self.markdownImagePolicy = markdownImagePolicy
            self.syntaxHighlightingEnabled = syntaxHighlightingEnabled
            self.externalEditorConfigured = externalEditorConfigured
            self.viewInLister = viewInLister
            self.openExternally = openExternally
            self.openWithDefaultApplication = openWithDefaultApplication
            self.performTextKeyEquivalent = performTextKeyEquivalent
        }
    }

    private struct OpenRequest {
        let id = UUID()
        let url: URL
        let parent: NSWindow?
        let mayPresent: () -> Bool
        let onOpenFailure: ((URL, TextDocumentError) -> Bool)?
        let status: (String) -> Void
        let task: Task<Result<LoadedTextDocument, TextDocumentError>, Never>
    }

    private let actions: Actions
    private let loadDocument: @Sendable (URL) throws -> LoadedTextDocument
    package private(set) var controllers: [TextEditorWindowController] = [] {
        didSet { updateKeyMonitor() }
    }
    private var pendingOpens: [URL: OpenRequest] = [:]
    private var keyMonitor: Any?
    public init(actions: Actions,
                loadDocument: @escaping @Sendable (URL) throws -> LoadedTextDocument = { try TextDocumentFile.load(from: $0) }) {
        self.actions = actions
        self.loadDocument = loadDocument
    }

    public var hasUnsavedChanges: Bool { controllers.contains { $0.hasUnsavedChanges } }
    public func controller(for url: URL) -> TextEditorWindowController? {
        let key = Self.key(for: url)
        return controllers.first { Self.key(for: $0.fileURL) == key }
    }
    package var isOpening: Bool { !pendingOpens.isEmpty }

    /// The callback may handle a binary, undecodable, or oversized file and return true to
    /// suppress the default sheet. Other read failures are reported through `status`.
    public func open(_ url: URL, parent: NSWindow?, mayPresent: @escaping () -> Bool = { true },
                     onOpenFailure: ((URL, TextDocumentError) -> Bool)? = nil,
                     status: @escaping (String) -> Void) {
        let key = Self.key(for: url)
        if let existing = controller(for: key) {
            existing.present()
            return
        }
        let fallback = ViewChangeTurn.origin(ofPendingWork: .user) == .automation ? nil : onOpenFailure
        let worker = Task.detached(priority: .userInitiated) { [loadDocument] () -> Result<LoadedTextDocument, TextDocumentError> in
            do {
                try Task.checkCancellation()
                return .success(try loadDocument(key))
            }
            catch let error as TextDocumentError { return .failure(error) }
            catch { return .failure(.ioFailure(EIO)) }
        }
        let request = OpenRequest(url: url, parent: parent, mayPresent: mayPresent,
                                  onOpenFailure: fallback, status: status, task: worker)
        pendingOpens.updateValue(request, forKey: key)?.task.cancel()
        Task { [weak self, requestID = request.id] in
            let result = await worker.value
            self?.finishOpening(key, requestID: requestID, result: result)
        }
    }

    private func finishOpening(_ url: URL, requestID: UUID, result: Result<LoadedTextDocument, TextDocumentError>) {
        guard let request = pendingOpens[url], request.id == requestID else { return }
        pendingOpens.removeValue(forKey: url)
        guard request.mayPresent() else { return }
        if let existing = controller(for: url) {
            existing.present()
            return
        }
        switch result {
        case .success(let loaded):
            present(loaded, parent: request.parent)
        case .failure(let error):
            switch error {
            case .binaryContent, .undecodable, .tooLarge:
                if request.onOpenFailure?(request.url, error) == true || pendingOpens[url] != nil { return }
            default: break
            }
            presentOpenFailure(error, for: url, parent: request.parent, status: request.status)
        }
    }

    @discardableResult
    package func present(_ loaded: LoadedTextDocument, parent: NSWindow?, remote: Bool = false) -> TextEditorWindowController {
        let controller = TextEditorWindowController(
            loaded: loaded,
            fontSize: actions.fontSize(),
            wordWrap: actions.wordWrap(),
            markdownImagePolicy: remote ? .none : actions.markdownImagePolicy(),
            syntaxHighlightingEnabled: actions.syntaxHighlightingEnabled()
        )
        controller.performTextKeyEquivalent = actions.performTextKeyEquivalent
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.controllers.removeAll { $0 === controller }
        }
        controller.otherEditor = { [weak self, weak controller] url in
            guard let self, let other = self.controller(for: url), other !== controller else { return nil }
            return other
        }
        controllers.append(controller)
        let offset = CGFloat((controllers.count - 1) % 8) * 22
        controller.showWindow(nil)
        WindowCentering.center(controller.window, on: parent)
        if offset > 0, let window = controller.window {
            window.setFrameOrigin(NSPoint(x: window.frame.minX + offset, y: window.frame.minY - offset))
        }
        controller.present()
        return controller
    }

    private func presentOpenFailure(_ error: TextDocumentError, for url: URL, parent: NSWindow?, status: (String) -> Void) {
        let name = url.lastPathComponent
        let alert = NSAlert()
        alert.informativeText = error.localizedDescription
        var handlers: [() -> Void] = []
        switch error {
        case .binaryContent, .undecodable:
            alert.messageText = String(localized: "“\(name)” cannot be opened as text.", comment: "Editor alert title for a binary or undecodable file.")
            alert.addButton(withTitle: String(localized: "View as Hex", comment: "Editor alert button that opens the file in the Lister hex view."))
            handlers.append { [actions] in actions.viewInLister(url, true) }
        case .tooLarge:
            alert.messageText = String(localized: "“\(name)” is too large for the built-in editor.", comment: "Editor alert title for a file above the size limit.")
            if actions.externalEditorConfigured() {
                alert.addButton(withTitle: String(localized: "Open in External Editor", comment: "Editor alert button that opens the configured external editor."))
                handlers.append { [actions] in actions.openExternally(url) }
            }
            alert.addButton(withTitle: String(localized: "View in Lister", comment: "Editor alert button that opens the file in the read-only Lister."))
            handlers.append { [actions] in actions.viewInLister(url, false) }
        default:
            status(String(localized: "Could not open “\(name)” in the editor: \(error.localizedDescription)", comment: "Status when the built-in editor cannot read a file."))
            return
        }
        alert.addButton(withTitle: String(localized: "Open with Default Application", comment: "Editor alert button that opens the file with its default application."))
        handlers.append { [actions] in actions.openWithDefaultApplication(url) }
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel button."))
        let respond: (NSApplication.ModalResponse) -> Void = { response in
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            if handlers.indices.contains(index) { handlers[index]() }
        }
        if let parent { alert.beginSheetModal(for: parent, completionHandler: respond) }
        else { respond(alert.runModal()) }
    }

    /// Asks about each editor with unsaved changes in turn. Completes with false when the user
    /// cancels or a save fails; editors that were saved or discarded are closed.
    public func reviewUnsavedChanges(completion: @escaping (Bool) -> Void) {
        guard let next = controllers.first(where: { $0.hasUnsavedChanges }) else {
            completion(true)
            return
        }
        next.reviewUnsavedChanges { [weak self] closed in
            guard closed, let self else { completion(false); return }
            self.reviewUnsavedChanges(completion: completion)
        }
    }

    public func applyViewerSettings(markdownImagePolicy: MarkdownImagePolicy, syntaxHighlightingEnabled: Bool) {
        for controller in controllers {
            controller.applyViewerSettings(markdownImagePolicy: controller.onRemoteSave == nil ? markdownImagePolicy : .none,
                                           syntaxHighlightingEnabled: syntaxHighlightingEnabled)
        }
    }

    package static func key(for url: URL) -> URL { url.resolvingSymlinksInPath().standardizedFileURL }

    /// Shows the editor's Find bar when its window is key.
    public func showFind(in window: NSWindow?) -> Bool {
        guard let controller = window?.windowController as? TextEditorWindowController,
              controllers.contains(where: { $0 === controller }) else { return false }
        controller.runTextFinder(.showFindInterface)
        return true
    }

    /// Editor shortcuts must win over the registry-built main menu, whose ⌘F and function
    /// keys act on panes. A local monitor sees key events for editor windows before any key-equivalent
    /// dispatch, so it is installed only while an editor is open.
    private func updateKeyMonitor() {
        if controllers.isEmpty {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        } else if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                MainActor.assumeIsolated {
                    guard let controller = (event.window as? TextEditorWindow)?.windowController as? TextEditorWindowController,
                          controller.handleKeyEquivalent(event) else { return event }
                    return nil
                }
            }
        }
    }
}

/// The built-in editor's window type; its key events are routed by `TextEditorCoordinator`.
package final class TextEditorWindow: NSWindow {}

@MainActor
public final class TextEditorWindowController: NSWindowController, NSWindowDelegate, NSTextViewDelegate, NSMenuItemValidation {
    public private(set) var fileURL: URL
    package private(set) var format: TextDocumentFormat
    private var savedEncoding: InspectorTextEncoding
    private var changeTracker: TextFileChangeTracker
    /// The file used several line-ending kinds; the first save asks before converting them all.
    package private(set) var hasMixedLineEndings: Bool
    public private(set) var hasUnsavedChanges = false {
        didSet { window?.isDocumentEdited = hasUnsavedChanges }
    }
    private var isClosingConfirmed = false
    private var isCheckingDisk = false
    private var wordWrap: Bool
    private var markdownImagePolicy: MarkdownImagePolicy
    private var syntaxHighlightingEnabled: Bool
    private var cachedPosition: TextLinePosition.Position?

    package let textView: NSTextView
    private let scrollView: NSScrollView
    private let splitView = NSSplitView()
    private let markdownScrollView = NSScrollView()
    private let markdownView = NativeMarkdownPreview.makeTextView()
    private let markdownPreviewButton = NSButton(checkboxWithTitle: String(localized: "Preview", comment: "Editor checkbox for the rendered Markdown preview."), target: nil, action: nil)
    private var markdownPreviewTask: Task<Void, Never>?
    private var markdownImageTask: Task<Void, Never>?
    private var syntaxHighlightTask: Task<Void, Never>?
    private let positionLabel = NSTextField(labelWithString: "")
    private let encodingPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let lineEndingPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let wrapCheckbox = NSButton(checkboxWithTitle: String(localized: "Soft Wrap", comment: "Editor status-bar toggle for wrapping long lines."), target: nil, action: nil)
    private let actionsPopup = NSPopUpButton(frame: .zero, pullsDown: true)

    fileprivate var performTextKeyEquivalent: ((NSWindow?, NSEvent) -> Bool)?
    package var onClose: (() -> Void)?
    package var remoteSession: RemoteEditSession?
    package var onRemoteSave: ((URL, Data, TextFileSnapshot) -> Void)?
    /// Returns another open editor already editing `url`, if any; Save As refuses such targets.
    var otherEditor: ((URL) -> TextEditorWindowController?)?

    init(loaded: LoadedTextDocument, fontSize: CGFloat, wordWrap: Bool,
         markdownImagePolicy: MarkdownImagePolicy = .all,
         syntaxHighlightingEnabled: Bool = true) {
        fileURL = loaded.url
        format = loaded.document.format
        savedEncoding = loaded.document.format.encoding
        changeTracker = TextFileChangeTracker(loaded: loaded.snapshot)
        hasMixedLineEndings = loaded.document.hasMixedLineEndings
        self.wordWrap = wordWrap
        self.markdownImagePolicy = markdownImagePolicy
        self.syntaxHighlightingEnabled = syntaxHighlightingEnabled
        scrollView = NSTextView.scrollableTextView()
        textView = scrollView.documentView as! NSTextView
        let window = TextEditorWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 640),
                                      styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                      backing: .buffered, defer: false)
        window.minSize = NSSize(width: 420, height: 260)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        buildInterface(fontSize: max(6, min(48, fontSize)))
        setText(loaded.document.text)
        updateWindowTitle()
        updateFormatControls()
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    // MARK: Interface

    private func buildInterface(fontSize: CGFloat) {
        guard let window, let content = window.contentView else { return }
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.usesFontPanel = false
        textView.smartInsertDeleteEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        textView.delegate = self
        textView.setAccessibilityIdentifier("text-editor-text-view")
        textView.setAccessibilityLabel(String(localized: "Editor text", comment: "Accessibility label for the built-in editor's text area."))
        scrollView.hasVerticalScroller = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        positionLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        positionLabel.setAccessibilityIdentifier("text-editor-position")
        positionLabel.setAccessibilityLabel(String(localized: "Cursor position", comment: "Accessibility label for the editor's line and column indicator."))

        for encoding in InspectorTextEncoding.allCases {
            encodingPopup.addItem(withTitle: encoding.displayName)
            encodingPopup.lastItem?.representedObject = encoding.rawValue
        }
        encodingPopup.target = self
        encodingPopup.action = #selector(changeEncoding(_:))
        encodingPopup.toolTip = String(localized: "Encoding used when saving", comment: "Tooltip for the editor's encoding menu.")
        encodingPopup.setAccessibilityIdentifier("text-editor-encoding")
        encodingPopup.setAccessibilityLabel(String(localized: "Text encoding", comment: "Accessibility label for the editor's encoding menu."))

        for ending in TextLineEnding.allCases {
            lineEndingPopup.addItem(withTitle: Self.title(for: ending))
            lineEndingPopup.lastItem?.representedObject = ending.rawValue
        }
        lineEndingPopup.target = self
        lineEndingPopup.action = #selector(changeLineEnding(_:))
        lineEndingPopup.toolTip = String(localized: "Line endings used when saving", comment: "Tooltip for the editor's line-ending menu.")
        lineEndingPopup.setAccessibilityIdentifier("text-editor-line-endings")
        lineEndingPopup.setAccessibilityLabel(String(localized: "Line endings", comment: "Accessibility label for the editor's line-ending menu."))

        wrapCheckbox.target = self
        wrapCheckbox.action = #selector(toggleWrap(_:))
        wrapCheckbox.setAccessibilityIdentifier("text-editor-wrap")

        let actionsMenu = NSMenu()
        let titleItem = NSMenuItem()
        titleItem.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: String(localized: "Editor actions", comment: "Accessibility label for the editor's actions menu."))
        actionsMenu.addItem(titleItem)
        actionsMenu.addItem(menuItem(String(localized: "Save", comment: "Editor action that saves the file."), #selector(saveDocument(_:)), key: "s"))
        actionsMenu.addItem(menuItem(String(localized: "Save As…", comment: "Editor action that saves the file under a new name."), #selector(saveDocumentAs(_:)), key: "S"))
        actionsMenu.addItem(menuItem(String(localized: "Revert to Saved", comment: "Editor action that discards changes and reloads the file."), #selector(revertDocument(_:))))
        actionsMenu.addItem(.separator())
        actionsMenu.addItem(menuItem(String(localized: "Go to Line…", comment: "Editor action that moves the cursor to a line number."), #selector(goToLine(_:)), key: "l"))
        actionsMenu.addItem(.separator())
        let reopenItem = NSMenuItem(title: String(localized: "Reopen with Encoding", comment: "Editor submenu that rereads the file using another encoding."), action: nil, keyEquivalent: "")
        let reopenMenu = NSMenu()
        for encoding in InspectorTextEncoding.allCases {
            let item = menuItem(encoding.displayName, #selector(reopenWithEncoding(_:)))
            item.representedObject = encoding.rawValue
            reopenMenu.addItem(item)
        }
        reopenItem.submenu = reopenMenu
        actionsMenu.addItem(reopenItem)
        actionsMenu.addItem(menuItem(String(localized: "Include Byte Order Mark", comment: "Editor toggle for writing a Unicode byte-order mark."), #selector(toggleByteOrderMark(_:))))
        actionsPopup.menu = actionsMenu
        actionsPopup.bezelStyle = .texturedRounded
        (actionsPopup.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        actionsPopup.setAccessibilityIdentifier("text-editor-actions")
        actionsPopup.setAccessibilityLabel(String(localized: "Editor actions", comment: "Accessibility label for the editor's actions menu."))

        for control in [encodingPopup, lineEndingPopup, actionsPopup] as [NSControl] { control.controlSize = .small; control.font = .systemFont(ofSize: NSFont.smallSystemFontSize) }
        wrapCheckbox.controlSize = .small
        wrapCheckbox.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        wrapCheckbox.state = wordWrap ? .on : .off
        markdownPreviewButton.controlSize = .small
        markdownPreviewButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        markdownPreviewButton.target = self
        markdownPreviewButton.action = #selector(toggleMarkdownPreview(_:))
        markdownPreviewButton.setAccessibilityIdentifier("text-editor-markdown-toggle")
        markdownPreviewButton.setAccessibilityLabel(String(localized: "Markdown preview", comment: "Accessibility label for the native Markdown preview."))
        markdownView.setAccessibilityIdentifier("text-editor-markdown-view")
        markdownScrollView.hasVerticalScroller = true
        markdownScrollView.autohidesScrollers = true

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let statusBar = NSStackView(views: [positionLabel, spacer, markdownPreviewButton, wrapCheckbox, lineEndingPopup, encodingPopup, actionsPopup])
        statusBar.orientation = .horizontal
        statusBar.spacing = 10
        statusBar.edgeInsets = NSEdgeInsets(top: 3, left: 10, bottom: 3, right: 8)
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        statusBar.setAccessibilityIdentifier("text-editor-status-bar")
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.translatesAutoresizingMaskIntoConstraints = false
        splitView.addArrangedSubview(scrollView)
        content.addSubview(splitView)
        content.addSubview(divider)
        content.addSubview(statusBar)
        NSLayoutConstraint.activate([
            splitView.topAnchor.constraint(equalTo: content.topAnchor),
            splitView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            splitView.bottomAnchor.constraint(equalTo: divider.topAnchor),
            divider.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            statusBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 28)
        ])
        applyWrap()
        window.initialFirstResponder = textView
        textView.nextKeyView = markdownPreviewButton
        markdownPreviewButton.nextKeyView = wrapCheckbox
        wrapCheckbox.nextKeyView = lineEndingPopup
        lineEndingPopup.nextKeyView = encodingPopup
        encodingPopup.nextKeyView = actionsPopup
        actionsPopup.nextKeyView = textView
    }

    private func menuItem(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private static func title(for ending: TextLineEnding) -> String {
        switch ending {
        case .lf: String(localized: "LF (macOS/Unix)", comment: "Line-ending option: line feed.")
        case .crlf: String(localized: "CRLF (Windows)", comment: "Line-ending option: carriage return and line feed.")
        case .cr: String(localized: "CR (Classic Mac)", comment: "Line-ending option: carriage return.")
        }
    }

    private func updateWindowTitle() {
        window?.title = fileURL.lastPathComponent
        window?.representedURL = fileURL
        window?.isDocumentEdited = hasUnsavedChanges
        let isMarkdown = ListerFormatClassifier.isMarkdown(fileURL)
        markdownPreviewButton.isHidden = !isMarkdown
        if !isMarkdown { hideMarkdownPreview() }
    }

    private func updateFormatControls() {
        encodingPopup.selectItem(at: InspectorTextEncoding.allCases.firstIndex(of: format.encoding) ?? 0)
        let endings = TextLineEnding.allCases
        while lineEndingPopup.numberOfItems > endings.count { lineEndingPopup.removeItem(at: endings.count) }
        if hasMixedLineEndings {
            lineEndingPopup.addItem(withTitle: String(localized: "Mixed (saves as \(format.lineEnding.rawValue.uppercased()))", comment: "Line-ending menu item for a file that uses several kinds. The value is LF, CRLF, or CR."))
            lineEndingPopup.selectItem(at: endings.count)
        } else {
            lineEndingPopup.selectItem(at: endings.firstIndex(of: format.lineEnding) ?? 0)
        }
    }

    private func updatePosition() {
        let text = textView.string as NSString
        let location = textView.selectedRange().location
        let hint = cachedPosition.flatMap { $0.location <= location ? $0 : nil }
        let position = TextLinePosition.position(at: location, in: text, startingFrom: hint)
        cachedPosition = position
        positionLabel.stringValue = String(localized: "Line \(position.line), Column \(position.column)", comment: "Editor status bar cursor position.")
    }

    private func setText(_ text: String) {
        textView.string = text
        textView.undoManager?.removeAllActions()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        cachedPosition = nil
        hasUnsavedChanges = false
        updatePosition()
        updateSyntaxHighlighting(immediate: true)
        updateMarkdownPreview(immediate: true)
    }

    fileprivate func applyViewerSettings(markdownImagePolicy: MarkdownImagePolicy, syntaxHighlightingEnabled: Bool) {
        let imagePolicyChanged = self.markdownImagePolicy != markdownImagePolicy
        let syntaxChanged = self.syntaxHighlightingEnabled != syntaxHighlightingEnabled
        self.markdownImagePolicy = markdownImagePolicy
        self.syntaxHighlightingEnabled = syntaxHighlightingEnabled
        if syntaxChanged { updateSyntaxHighlighting(immediate: true) }
        if imagePolicyChanged || syntaxChanged { updateMarkdownPreview(immediate: true) }
    }

    private func updateSyntaxHighlighting(immediate: Bool) {
        syntaxHighlightTask?.cancel()
        syntaxHighlightTask = nil
        guard syntaxHighlightingEnabled else {
            SyntaxHighlightStyler.clearTemporaryHighlighting(in: textView)
            return
        }
        guard !textView.hasMarkedText() else { return }
        let source = textView.string
        let utf16Length = (source as NSString).length
        guard utf16Length <= SyntaxHighlighter.maximumHighlightUTF16Length,
              let language = SyntaxHighlighter.detect(for: fileURL, textPrefix: String(source.prefix(512))) else {
            SyntaxHighlightStyler.clearTemporaryHighlighting(in: textView)
            return
        }
        if immediate || utf16Length <= 32_768 {
            let tokens = SyntaxHighlighter.tokenize(source, language: language)
            SyntaxHighlightStyler.applyTokens(tokens, expectedUTF16Length: utf16Length, to: textView)
            return
        }
        syntaxHighlightTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 80_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            let tokens = await Task.detached(priority: .userInitiated) {
                SyntaxHighlighter.tokenize(source, language: language)
            }.value
            guard let self, !Task.isCancelled, !self.textView.hasMarkedText() else { return }
            SyntaxHighlightStyler.applyTokens(tokens, expectedUTF16Length: utf16Length, to: self.textView)
        }
    }

    private func applyWrap() {
        guard let container = textView.textContainer else { return }
        let unlimited = CGFloat.greatestFiniteMagnitude
        if wordWrap {
            scrollView.hasHorizontalScroller = false
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            container.widthTracksTextView = true
            container.containerSize = NSSize(width: scrollView.contentSize.width, height: unlimited)
            textView.setFrameSize(NSSize(width: scrollView.contentSize.width, height: textView.frame.height))
        } else {
            scrollView.hasHorizontalScroller = true
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = [.width, .height]
            textView.maxSize = NSSize(width: unlimited, height: unlimited)
            container.widthTracksTextView = false
            container.containerSize = NSSize(width: unlimited, height: unlimited)
        }
    }

    @objc private func toggleMarkdownPreview(_ sender: NSButton) {
        guard !sender.isHidden, sender.state == .on else { hideMarkdownPreview(); return }
        if markdownScrollView.superview == nil {
            splitView.addArrangedSubview(markdownScrollView)
            splitView.setPosition((splitView.bounds.width - splitView.dividerThickness) / 2, ofDividerAt: 0)
            markdownView.frame.size = markdownScrollView.contentSize
            markdownScrollView.documentView = markdownView
        }
        updateMarkdownPreview(immediate: true)
    }

    private func hideMarkdownPreview() {
        markdownPreviewTask?.cancel()
        markdownPreviewTask = nil
        markdownImageTask?.cancel()
        markdownImageTask = nil
        NativeMarkdownPreview.cancelRender(in: markdownView)
        markdownPreviewButton.state = .off
        guard markdownScrollView.superview != nil else { return }
        if window?.firstResponder === markdownView { window?.makeFirstResponder(textView) }
        splitView.removeArrangedSubview(markdownScrollView)
        markdownScrollView.removeFromSuperview()
        markdownView.string = ""
        splitView.adjustSubviews()
    }

    private func updateMarkdownPreview(immediate: Bool = false) {
        guard markdownScrollView.superview != nil else { return }
        markdownPreviewTask?.cancel()
        markdownImageTask?.cancel()
        markdownImageTask = nil
        let fontSize = textView.font?.pointSize ?? 12
        let documentURL = self.fileURL
        let imagePolicy = self.markdownImagePolicy
        let syntaxHighlighting = self.syntaxHighlightingEnabled
        markdownPreviewTask = Task { [weak self] in
            do {
                if !immediate { try await Task.sleep(nanoseconds: 150_000_000) }
                guard let source = self?.textView.string else { return }
                let parsed = try await NativeMarkdownPreview.shared.parse(source)
                guard let self, !Task.isCancelled else { return }
                self.markdownImageTask = NativeMarkdownPreview.render(
                    parsed,
                    in: self.markdownView,
                    fontSize: fontSize,
                    documentURL: documentURL,
                    imagePolicy: imagePolicy,
                    syntaxHighlighting: syntaxHighlighting
                )
            } catch {
                guard let self, !Task.isCancelled else { return }
                NativeMarkdownPreview.cancelRender(in: self.markdownView)
                self.markdownView.string = (error as? NativeMarkdownPreview.PreviewError)?.localizedDescription
                    ?? NativeMarkdownPreview.PreviewError.cannotRender.localizedDescription
            }
        }
    }

    public func present() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(textView)
    }

    // MARK: Keyboard

    func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        if performTextKeyEquivalent?(window, event) == true { return true }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let characters = event.charactersIgnoringModifiers ?? ""
        // Function keys are pane commands in the main menu (F5 copy, F8 delete…); never let them
        // act on the panes while an editor window is key.
        if !flags.contains(.command), let scalar = characters.unicodeScalars.first, (0xF704...0xF717).contains(scalar.value) {
            return true
        }
        guard flags.contains(.command) else { return false }
        let finder = runTextFinder
        switch (characters.lowercased(), flags.subtracting(.command)) {
        case ("s", []): saveDocument(nil)
        case ("s", [.shift]): saveDocumentAs(nil)
        case ("w", []): window?.performClose(nil)
        case ("z", []): undoManagerForEditing?.undo()
        case ("z", [.shift]): undoManagerForEditing?.redo()
        case ("f", []): finder(.showFindInterface)
        case ("f", [.option]): finder(.showReplaceInterface)
        case ("g", []): finder(.nextMatch)
        case ("g", [.shift]): finder(.previousMatch)
        case ("e", []): finder(.setSearchString)
        case ("l", []): goToLine(nil)
        default: return false
        }
        return true
    }

    fileprivate func runTextFinder(_ action: NSTextFinder.Action) {
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        textView.performTextFinderAction(sender)
    }

    /// The undo manager of the focused text: the editor or its find field.
    private var undoManagerForEditing: UndoManager? { window?.firstResponder?.undoManager ?? textView.undoManager }

    // MARK: Text view delegate

    public func textDidChange(_ notification: Notification) {
        cachedPosition = nil
        hasUnsavedChanges = true
        updatePosition()
        updateSyntaxHighlighting(immediate: false)
        updateMarkdownPreview()
    }

    public func textViewDidChangeSelection(_ notification: Notification) { updatePosition() }

    // MARK: Format changes

    @objc private func changeEncoding(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let encoding = InspectorTextEncoding(rawValue: raw), encoding != format.encoding else { return }
        let converted = format.converting(to: encoding)
        do {
            _ = try TextDocumentCodec.encode(textView.string, format: converted)
        } catch {
            updateFormatControls()
            showError(String(localized: "Cannot convert to \(encoding.displayName).", comment: "Editor alert title when the text does not fit the chosen encoding."), error)
            return
        }
        format = converted
        hasUnsavedChanges = true
    }

    @objc private func changeLineEnding(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String, let ending = TextLineEnding(rawValue: raw),
              ending != format.lineEnding || hasMixedLineEndings else { updateFormatControls(); return }
        format.lineEnding = ending
        hasMixedLineEndings = false
        updateFormatControls()
        hasUnsavedChanges = true
    }

    @objc private func toggleByteOrderMark(_ sender: Any?) {
        guard TextDocumentFormat.supportsByteOrderMark(format.encoding) else { return }
        format.includesByteOrderMark.toggle()
        hasUnsavedChanges = true
    }

    @objc private func toggleWrap(_ sender: NSButton) {
        wordWrap = sender.state == .on
        applyWrap()
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggleByteOrderMark(_:)):
            menuItem.state = format.includesByteOrderMark ? .on : .off
            return TextDocumentFormat.supportsByteOrderMark(format.encoding)
        case #selector(revertDocument(_:)), #selector(reopenWithEncoding(_:)):
            if menuItem.action == #selector(reopenWithEncoding(_:)) {
                menuItem.state = (menuItem.representedObject as? String) == format.encoding.rawValue ? .on : .off
            }
            return TextFileSnapshot.current(at: fileURL) != nil
        default:
            return true
        }
    }

    // MARK: Saving

    @objc package func saveDocument(_ sender: Any?) { save(completion: nil) }

    /// Saves to the current URL, confirming first when the file on disk is not the version this
    /// window loaded or last saved (including changes the user chose to keep editing over).
    func save(completion: ((Bool) -> Void)?) {
        if remoteSession?.requiresLocalSave == true {
            chooseSaveDestination(completion: completion)
            return
        }
        guard !changeTracker.requiresOverwriteConfirmation(TextFileSnapshot.current(at: fileURL)) else {
            let alert = NSAlert()
            alert.messageText = String(localized: "“\(fileURL.lastPathComponent)” was changed by another application since it was opened.", comment: "Editor alert before overwriting a file changed on disk.")
            alert.informativeText = String(localized: "Saving will replace those changes.", comment: "Editor alert explanation before overwriting external changes.")
            alert.addButton(withTitle: String(localized: "Overwrite", comment: "Editor button that saves over external changes."))
            alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel button."))
            beginSheet(alert) { [weak self] response in
                guard let self else { return }
                if response == .alertFirstButtonReturn { self.write(to: self.fileURL, completion: completion) }
                else { completion?(false) }
            }
            return
        }
        write(to: fileURL, completion: completion)
    }

    @objc package func saveDocumentAs(_ sender: Any?) { chooseSaveDestination(completion: nil) }

    private func chooseSaveDestination(completion: ((Bool) -> Void)?) {
        guard let window else { completion?(false); return }
        let panel = NSSavePanel()
        if onRemoteSave == nil { panel.directoryURL = fileURL.deletingLastPathComponent() }
        panel.nameFieldStringValue = fileURL.lastPathComponent
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { completion?(false); return }
            self.saveAs(to: url, completion: completion)
        }
    }

    /// Saves under `url` and continues editing that file. A file already open in another editor
    /// window is refused, since writing it would leave that window's text out of date and two
    /// windows editing one file; the user closes the other window first.
    package func saveAs(to url: URL, completion: ((Bool) -> Void)?) {
        let destination = TextEditorCoordinator.key(for: url)
        if let other = otherEditor?(destination) {
            let alert = NSAlert()
            alert.messageText = String(localized: "“\(destination.lastPathComponent)” is open in another editor window.", comment: "Editor alert when Save As targets a file already open in another editor.")
            alert.informativeText = String(localized: "Close that window first, or choose another name.", comment: "Editor explanation when Save As targets a file already open in another editor.")
            alert.addButton(withTitle: String(localized: "OK", comment: "Acknowledge button."))
            beginSheet(alert) { [weak self, weak other] _ in
                // The other window may have been closed while this sheet was showing; bringing a
                // closed, no-longer-tracked editor back would hide its later edits from quit review.
                if let other, let current = self?.otherEditor?(destination), current === other {
                    other.window?.orderFront(nil)
                }
                completion?(false)
            }
            return
        }
        write(to: destination) { [weak self] saved in
            if saved, let self, destination != self.fileURL {
                self.fileURL = destination
                self.updateWindowTitle()
                self.updateSyntaxHighlighting(immediate: true)
                self.updateMarkdownPreview(immediate: true)
            }
            completion?(saved)
        }
    }

    /// Writes the text, first confirming that mixed line endings will be converted to one kind.
    private func write(to url: URL, completion: ((Bool) -> Void)?) {
        guard hasMixedLineEndings else { performWrite(to: url, completion: completion); return }
        let alert = NSAlert()
        alert.messageText = String(localized: "“\(fileURL.lastPathComponent)” has mixed line endings.", comment: "Editor alert before saving a file that uses several line-ending kinds.")
        alert.informativeText = String(localized: "Saving converts every line ending to \(Self.title(for: format.lineEnding)). To use another kind, choose it from the line-ending menu first.", comment: "Editor explanation before normalizing mixed line endings. The value is a line-ending name such as CRLF (Windows).")
        alert.addButton(withTitle: String(localized: "Convert and Save", comment: "Editor button that normalizes mixed line endings and saves."))
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel button."))
        beginSheet(alert) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { completion?(false); return }
            self.performWrite(to: url) { saved in
                if saved {
                    self.hasMixedLineEndings = false
                    self.updateFormatControls()
                }
                completion?(saved)
            }
        }
    }

    private func performWrite(to url: URL, completion: ((Bool) -> Void)?) {
        do {
            let data = try TextDocumentCodec.encode(textView.string, format: format)
            if let remoteSession, remoteSession.fileURL == url {
                guard !remoteSession.requiresLocalSave else { throw TextDocumentError.readOnly }
                try RemoteEditSession.validateEncodedSize(data)
                try remoteSession.validateWorkingCopy()
            }
            let snapshot = try TextDocumentFile.write(data, to: url, discardingTextEncodingAttribute: format.encoding != savedEncoding)
            changeTracker.didLoadOrSave(snapshot)
            savedEncoding = format.encoding
            hasUnsavedChanges = false
            onRemoteSave?(url, data, snapshot)
            completion?(true)
        } catch {
            showError(String(localized: "Could not save “\(url.lastPathComponent)”.", comment: "Editor alert title when saving fails."), error) {
                completion?(false)
            }
        }
    }

    @objc func revertDocument(_ sender: Any?) {
        confirmDiscard(String(localized: "Revert “\(fileURL.lastPathComponent)” to the saved version?", comment: "Editor confirmation before reverting unsaved changes."),
                       button: String(localized: "Revert", comment: "Editor button that discards changes and reloads the file.")) { [weak self] in
            self?.reload(encoding: self?.savedEncoding)
        }
    }

    @objc private func reopenWithEncoding(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let encoding = InspectorTextEncoding(rawValue: raw) else { return }
        confirmDiscard(String(localized: "Reopen “\(fileURL.lastPathComponent)” as \(encoding.displayName)?", comment: "Editor confirmation before rereading a file with another encoding."),
                       button: String(localized: "Reopen", comment: "Editor button that rereads the file.")) { [weak self] in
            self?.reload(encoding: encoding)
        }
    }

    private func confirmDiscard(_ message: String, button: String, perform: @escaping () -> Void) {
        guard hasUnsavedChanges else { perform(); return }
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = String(localized: "Your unsaved changes will be lost.", comment: "Editor warning that unsaved changes will be discarded.")
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel button."))
        beginSheet(alert) { response in if response == .alertFirstButtonReturn { perform() } }
    }

    /// Rereads the file from disk, keeping the cursor line when possible.
    package func reload(encoding: InspectorTextEncoding? = nil) {
        do {
            let loaded = try TextDocumentFile.load(from: fileURL, encoding: encoding)
            let line = TextLinePosition.position(at: textView.selectedRange().location, in: textView.string as NSString).line
            format = loaded.document.format
            savedEncoding = format.encoding
            changeTracker.didLoadOrSave(loaded.snapshot)
            hasMixedLineEndings = loaded.document.hasMixedLineEndings
            setText(loaded.document.text)
            if let location = TextLinePosition.location(ofLine: line, in: textView.string as NSString) {
                textView.setSelectedRange(NSRange(location: location, length: 0))
                textView.scrollRangeToVisible(NSRange(location: location, length: 0))
            }
            updateFormatControls()
        } catch {
            showError(String(localized: "Could not reload “\(fileURL.lastPathComponent)”.", comment: "Editor alert title when rereading a file fails."), error)
        }
    }

    // MARK: Go to line

    @objc func goToLine(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Go to Line", comment: "Go to line alert title in the Lister.")
        let field = NSTextField(string: "")
        field.placeholderString = String(localized: "Line number", comment: "Example input for a Lister line number.")
        field.frame = NSRect(x: 0, y: 0, width: 220, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Go", comment: "Navigate to the requested line or file offset."))
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel navigation in the Lister."))
        alert.window.initialFirstResponder = field
        beginSheet(alert) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.moveCursor(toLine: field.stringValue)
        }
    }

    @discardableResult
    func moveCursor(toLine value: String) -> Bool {
        let text = textView.string as NSString
        guard let line = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)),
              let location = TextLinePosition.location(ofLine: line, in: text) else {
            NSSound.beep()
            return false
        }
        let range = NSRange(location: location, length: 0)
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
        window?.makeFirstResponder(textView)
        return true
    }

    // MARK: Closing and external changes

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard hasUnsavedChanges, !isClosingConfirmed else { return true }
        reviewUnsavedChanges { _ in }
        return false
    }

    /// Asks whether to save unsaved changes, then closes the window unless the user cancels.
    fileprivate func reviewUnsavedChanges(completion: @escaping (Bool) -> Void) {
        guard hasUnsavedChanges else { closeConfirmed(); completion(true); return }
        present()
        let alert = NSAlert()
        alert.messageText = String(localized: "Do you want to save the changes made to “\(fileURL.lastPathComponent)”?", comment: "Editor prompt when closing a file with unsaved changes.")
        alert.informativeText = String(localized: "Your changes will be lost if you don’t save them.", comment: "Editor explanation when closing with unsaved changes.")
        alert.addButton(withTitle: String(localized: "Save", comment: "Editor button that saves the file."))
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel button."))
        let discard = alert.addButton(withTitle: String(localized: "Don’t Save", comment: "Editor button that closes without saving."))
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = [.command]
        discard.hasDestructiveAction = true
        beginSheet(alert) { [weak self] response in
            guard let self else { completion(false); return }
            switch response {
            case .alertFirstButtonReturn:
                self.save { saved in
                    if saved { self.closeConfirmed() }
                    completion(saved)
                }
            case .alertThirdButtonReturn:
                self.closeConfirmed()
                completion(true)
            default:
                completion(false)
            }
        }
    }

    private func closeConfirmed() {
        isClosingConfirmed = true
        close()
    }

    public func windowWillClose(_ notification: Notification) {
        syntaxHighlightTask?.cancel()
        syntaxHighlightTask = nil
        hideMarkdownPreview()
        onClose?()
        onClose = nil
    }

    public func windowDidBecomeKey(_ notification: Notification) { checkForExternalChanges() }

    /// Offers to reload when the file changed on disk since it was opened or saved and the user has
    /// not already been told about that change.
    package func checkForExternalChanges() {
        guard !isCheckingDisk, window?.attachedSheet == nil else { return }
        let current = TextFileSnapshot.current(at: fileURL)
        guard changeTracker.shouldNotify(current) else { return }
        let name = fileURL.lastPathComponent
        let alert = NSAlert()
        isCheckingDisk = true
        guard current != nil else {
            changeTracker.acknowledge(nil)
            hasUnsavedChanges = true
            alert.messageText = String(localized: "“\(name)” was moved or deleted.", comment: "Editor alert when the edited file disappears.")
            alert.informativeText = String(localized: "Saving will create it again at its original location.", comment: "Editor explanation after the edited file disappears.")
            alert.addButton(withTitle: String(localized: "OK", comment: "Acknowledge button."))
            beginSheet(alert) { [weak self] _ in self?.isCheckingDisk = false }
            return
        }
        alert.messageText = String(localized: "“\(name)” was changed by another application.", comment: "Editor alert when the edited file changes on disk.")
        alert.informativeText = hasUnsavedChanges
            ? String(localized: "Reload it from disk? Your unsaved changes in this window will be lost.", comment: "Editor reload explanation when there are unsaved changes.")
            : String(localized: "Reload it from disk to see the latest version?", comment: "Editor reload explanation without unsaved changes.")
        alert.addButton(withTitle: String(localized: "Reload", comment: "Editor button that rereads the changed file."))
        alert.addButton(withTitle: String(localized: "Keep Editing", comment: "Editor button that ignores the external change."))
        beginSheet(alert) { [weak self] response in
            guard let self else { return }
            self.isCheckingDisk = false
            if response == .alertFirstButtonReturn { self.reload(encoding: self.format.encoding) }
            // Keep Editing: stop asking about this change, but saving still confirms replacing it.
            else { self.changeTracker.acknowledge(current) }
        }
    }

    // MARK: Alerts

    private func beginSheet(_ alert: NSAlert, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        guard let window else { completion(alert.runModal()); return }
        alert.beginSheetModal(for: window, completionHandler: completion)
    }

    private func showError(_ title: String, _ error: Error, completion: (() -> Void)? = nil) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: String(localized: "OK", comment: "Acknowledge button."))
        beginSheet(alert) { _ in completion?() }
    }
}
