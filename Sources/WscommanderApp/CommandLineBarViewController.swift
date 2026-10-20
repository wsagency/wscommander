import AppKit
import WscommanderCore

@MainActor
public final class CommandLineBarViewController: NSViewController {
    private let field = CommandInputField(frame: .zero)
    private let prompt = NSTextField(labelWithString: "")
    private let terminalButton = NSButton(checkboxWithTitle: "Run in Terminal", target: nil, action: nil)
    private let stopButton = NSButton(title: "Stop", target: nil, action: nil)
    private let outputView = NSTextView(frame: .zero)
    private let outputScroll = NSScrollView()
    private let outputStatus = NSTextField(labelWithString: "")
    private var history = CommandLineHistory()
    private var historyIndex: Int?
    private var directory: URL
    private var shellTask: Task<Void, Never>?
    private var executionGeneration = 0
    public var onChangeDirectory: ((URL) -> Void)?
    public var onOpen: ((URL) -> Void)?
    public var currentFileNameProvider: (() -> String?)?
    public var currentFilePathProvider: (() -> URL?)?

    public init(directory: URL) { self.directory = directory.standardizedFileURL; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    public override func loadView() {
        let root = NSView()
        prompt.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular); prompt.setAccessibilityLabel("Current directory")
        field.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular); field.placeholderString = "Enter command"; field.setAccessibilityLabel("Command line")
        field.onHistory = { [weak self] direction in self?.moveHistory(direction) }
        field.onSubmit = { [weak self] in self?.executeCurrent() }
        field.onInsertCurrentName = { [weak self] full in self?.insertCurrent(fullPath: full) }
        terminalButton.setAccessibilityLabel("Run shell command in Terminal")
        stopButton.target = self; stopButton.action = #selector(stopExecution); stopButton.isHidden = true; stopButton.setAccessibilityLabel("Stop command")
        outputView.isEditable = false; outputView.isSelectable = true; outputView.font = .monospacedSystemFont(ofSize: 11, weight: .regular); outputView.setAccessibilityLabel("Command output")
        outputScroll.documentView = outputView; outputScroll.hasVerticalScroller = true; outputScroll.heightAnchor.constraint(equalToConstant: 110).isActive = true
        let row = NSStackView(views: [prompt, field, terminalButton, stopButton]); row.orientation = .horizontal; row.spacing = 8
        prompt.setContentHuggingPriority(.required, for: .horizontal); field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let content = NSStackView(views: [row, outputScroll, outputStatus]); content.orientation = .vertical; content.alignment = .leading; content.spacing = 5; content.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        content.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(content)
        NSLayoutConstraint.activate([content.leadingAnchor.constraint(equalTo: root.leadingAnchor), content.trailingAnchor.constraint(equalTo: root.trailingAnchor), content.topAnchor.constraint(equalTo: root.topAnchor), content.bottomAnchor.constraint(equalTo: root.bottomAnchor), row.widthAnchor.constraint(equalTo: content.widthAnchor), field.widthAnchor.constraint(greaterThanOrEqualToConstant: 80), outputScroll.widthAnchor.constraint(equalTo: content.widthAnchor)])
        view = root; updatePrompt(); outputScroll.isHidden = true; outputStatus.isHidden = true
    }

    public func setCurrentDirectory(_ url: URL) { directory = url.standardizedFileURL; updatePrompt() }
    public func insertText(_ text: String) {
        guard isViewLoaded else { return }
        if let editor = field.currentEditor() { editor.insertText(text) }
        else { field.insertText(text) }
    }
    public func focusCommandLine() { _ = view; view.window?.makeFirstResponder(field) }

    private func updatePrompt() { prompt.stringValue = "\(directory.path) ›"; prompt.toolTip = directory.path }
    private func moveHistory(_ direction: Int) {
        if history.commands.isEmpty { return }
        if direction < 0 { historyIndex = min((historyIndex ?? -1) + 1, history.commands.count - 1) }
        else { historyIndex = max((historyIndex ?? history.commands.count) - 1, 0) }
        field.stringValue = history.commands[historyIndex!]; field.currentEditor()?.moveToEndOfDocument(nil)
    }
    private func executeCurrent() {
        let command = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines); guard !command.isEmpty else { return }
        history.add(command); historyIndex = nil; field.stringValue = ""
        switch CommandLineInterpreter.parse(command, currentDirectory: directory) {
        case .changeDirectory(let url): onChangeDirectory?(url)
        case .openItem(let url): onOpen?(url)
        case .runShell(let shell, let workingDirectory):
            if terminalButton.state == .on { openInTerminal(workingDirectory) }
            else { runShell(shell, at: workingDirectory) }
        }
    }
    private func runShell(_ command: String, at workingDirectory: URL) {
        shellTask?.cancel(); executionGeneration += 1; let generation = executionGeneration
        stopButton.isHidden = false; outputScroll.isHidden = false; outputStatus.isHidden = true; outputView.textStorage?.setAttributedString(NSAttributedString(string: "Running…\n", attributes: [.foregroundColor: NSColor.secondaryLabelColor]))
        shellTask = Task { [weak self] in
            do {
                let result = try await CommandLineInterpreter.execute(command: command, workingDirectory: workingDirectory, outputLimit: 1024 * 1024)
                guard let self, self.executionGeneration == generation else { return }
                self.appendOutput(result.standardOutput, color: .labelColor)
                self.appendOutput(result.standardError, color: .systemRed)
                self.outputStatus.stringValue = "Exit status: \(result.exitStatus)\(result.timedOut ? " (timed out)" : "")\(result.outputTruncated ? " — output truncated" : "")"
                self.outputStatus.isHidden = false; self.stopButton.isHidden = true; self.shellTask = nil
            } catch is CancellationError {
                guard let self, self.executionGeneration == generation else { return }; self.outputStatus.stringValue = "Stopped"; self.outputStatus.isHidden = false; self.stopButton.isHidden = true; self.shellTask = nil
            } catch {
                guard let self, self.executionGeneration == generation else { return }; self.appendOutput(error.localizedDescription, color: .systemRed); self.outputStatus.stringValue = "Command failed"; self.outputStatus.isHidden = false; self.stopButton.isHidden = true; self.shellTask = nil
            }
        }
    }
    private func appendOutput(_ text: String, color: NSColor) {
        guard !text.isEmpty else { return }
        let addition = NSAttributedString(string: text + (text.hasSuffix("\n") ? "" : "\n"), attributes: [.foregroundColor: color])
        outputView.textStorage?.append(addition); outputView.scrollToEndOfDocument(nil)
    }
    @objc private func stopExecution() { executionGeneration += 1; shellTask?.cancel(); shellTask = nil; stopButton.isHidden = true; outputStatus.stringValue = "Stopping…"; outputStatus.isHidden = false }
    private func openInTerminal(_ directory: URL) {
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app", isDirectory: true)
        NSWorkspace.shared.open([directory], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            guard let error else { return }
            DispatchQueue.main.async { self?.appendOutput("Could not open Terminal: \(error.localizedDescription)", color: .systemRed); self?.outputScroll.isHidden = false }
        }
    }
    private func insertCurrent(fullPath: Bool) {
        guard let url = currentFilePathProvider?() else { return }
        let value = fullPath ? url.path : (currentFileNameProvider?() ?? url.lastPathComponent)
        insertText(Self.shellQuote(value))
    }
    private static func shellQuote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

private final class CommandInputField: NSTextField {
    var onHistory: ((Int) -> Void)?
    var onSubmit: (() -> Void)?
    var onInsertCurrentName: ((Bool) -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 126 { onHistory?(-1); return }
        if event.keyCode == 125 { onHistory?(1); return }
        if event.keyCode == 36 || event.keyCode == 76 {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains([.control, .shift]) { onInsertCurrentName?(true); return }
            if flags.contains(.control) || flags.contains(.command) { onInsertCurrentName?(false); return }
            onSubmit?(); return
        }
        super.keyDown(with: event)
    }
}
