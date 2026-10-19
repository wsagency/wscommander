import AppKit
import WscommanderCore

@MainActor
final class FileInspectorWindowController: NSWindowController, NSWindowDelegate {
    private var url: URL
    private let inspector = LocalFileInspector()
    private let modeChoice = NSSegmentedControl(labels: ["Text", "Hex"], trackingMode: .selectOne, target: nil, action: nil)
    private let prefixChoice = NSPopUpButton()
    private let fallbackChoice = NSPopUpButton()
    private let fileInfo = NSTextField(wrappingLabelWithString: "Reading a bounded file prefix…")
    private let textView = NSTextView()
    private let expectedHashField = NSTextField()
    private let computeButton = NSButton(title: "Compute SHA-256", target: nil, action: nil)
    private let verifyButton = NSButton(title: "Verify", target: nil, action: nil)
    private let digestStatus = NSTextField(wrappingLabelWithString: "SHA-256 has not been computed.")
    private let hashProgress = NSProgressIndicator()
    private var inspection: FileInspection?
    private var inspectionError: Error?
    private var inspectionTask: Task<Void, Never>?
    private var checksumTask: Task<ChecksumResult, Error>?
    private var verificationTask: Task<Bool, Error>?
    private var inspectionGeneration = UUID()
    private var checksumGeneration = UUID()
    private var checksumResult: ChecksumResult?
    private var fileSummary = ""

    init(url: URL) {
        self.url = url.standardizedFileURL
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 620), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "File Inspector"
        window.minSize = NSSize(width: 680, height: 460)
        super.init(window: window)
        window.delegate = self
        buildInterface()
        loadPreview()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func inspect(_ url: URL) {
        let standardized = url.standardizedFileURL
        guard self.url != standardized else {
            if window?.isVisible != true { loadPreview() }
            showWindow(self)
            window?.makeKeyAndOrderFront(self)
            return
        }
        inspectionTask?.cancel()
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

    func windowWillClose(_ notification: Notification) {
        inspectionGeneration = UUID()
        checksumGeneration = UUID()
        inspectionTask?.cancel()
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

        let encodings: [(String, InspectorTextEncoding)] = [
            ("UTF-8 (automatic)", .utf8),
            ("Windows-1252", .windowsCP1252),
            ("ISO Latin-1", .isoLatin1),
            ("UTF-16 LE", .utf16LittleEndian),
            ("UTF-16 BE", .utf16BigEndian)
        ]
        for (title, encoding) in encodings {
            fallbackChoice.addItem(withTitle: title)
            fallbackChoice.selectedItem?.representedObject = nil
            fallbackChoice.lastItem?.representedObject = encoding.rawValue
        }
        fallbackChoice.selectItem(at: 0)
        fallbackChoice.target = self
        fallbackChoice.action = #selector(fallbackChanged(_:))
        fallbackChoice.setAccessibilityIdentifier("inspector-fallback-encoding")

        textView.isEditable = false
        textView.isSelectable = true
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.setAccessibilityIdentifier("inspector-text-view")
        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true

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
        if modeChoice.selectedSegment == 1 {
            textView.string = inspection.hexDump
        } else if let text = inspection.text {
            textView.string = text
            if let encoding = inspection.textEncodingUsed {
                fileInfo.stringValue += " · Text: \(encoding.displayName)"
            }
        } else {
            textView.string = "The prefix is not valid UTF-8. Select a fallback encoding to view it as text, or switch to Hex."
        }
    }

    @objc private func modeChanged(_ sender: Any?) { renderInspection() }
    @objc private func prefixChanged(_ sender: Any?) { loadPreview() }
    @objc private func fallbackChanged(_ sender: Any?) { loadPreview() }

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
