import AppKit
import WscommanderCore

@MainActor
public final class CommandLineBarViewController: NSViewController, NSTextFieldDelegate {
    private let field = NSTextField(frame: .zero)
    private let prompt = NSTextField(labelWithString: "")
    private let terminalButton = NSButton(checkboxWithTitle: "Run in Terminal", target: nil, action: nil)
    private let stopButton = NSButton(title: "Stop", target: nil, action: nil)
    private let closeOutputButton = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close command output") ?? NSImage(), target: nil, action: nil)
    private let outputView = NSTextView(frame: .zero)
    private let outputScroll = NSScrollView()
    private let outputStatus = NSTextField(labelWithString: "")
    private let outputDrawer = NSView()
    private var history = CommandLineHistory()
    private var historyIndex: Int?
    private var directory: URL
    private var shellTask: Task<Void, Never>?
    private var executionGeneration = 0
    public var onChangeDirectory: ((URL) -> Void)?
    public var onOpen: ((URL) -> Void)?
    public var currentFileNameProvider: (() -> String?)?
    public var currentFilePathProvider: (() -> URL?)?
    public var onCommand: ((String) -> Bool)?
    public var onRouteCommand: ((NSEvent, BindingScope) -> Bool)?
    public var onInvokeCommand: ((CommandID) -> Bool)?
    public var onCancel: (() -> Void)?
    public var onOutputVisibilityChange: ((Bool) -> Void)?
    private var shellUnavailableMessage: String?

    public var outputDrawerView: NSView {
        _ = view
        return outputDrawer
    }
    public var hasCommandOutput: Bool { !outputView.string.isEmpty || !outputStatus.stringValue.isEmpty }
    public var focusField: NSView { field }

    public init(directory: URL) { self.directory = directory.standardizedFileURL; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    public override func loadView() {
        let root = NSView()
        prompt.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        prompt.setAccessibilityLabel("Current directory")
        prompt.cell?.lineBreakMode = .byTruncatingHead
        field.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        field.placeholderString = "Enter command"
        field.setAccessibilityLabel("Command line")
        field.setAccessibilityIdentifier("command-line-input")
        field.delegate = self
        terminalButton.setAccessibilityLabel("Run shell command in Terminal")
        terminalButton.setAccessibilityIdentifier("command-line-terminal-toggle")
        stopButton.target = self
        stopButton.action = #selector(stopExecution)
        stopButton.isHidden = true
        stopButton.setAccessibilityLabel("Stop command")
        closeOutputButton.target = self
        closeOutputButton.action = #selector(closeOutput)
        closeOutputButton.bezelStyle = .toolbar
        closeOutputButton.setAccessibilityLabel("Close command output")
        outputView.isEditable = false
        outputView.isSelectable = true
        outputView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        outputView.setAccessibilityLabel("Command output")
        outputView.setAccessibilityIdentifier("command-output-text")
        outputScroll.documentView = outputView
        outputScroll.hasVerticalScroller = true
        let row = NSStackView(views: [prompt, field, terminalButton, stopButton])
        row.orientation = .horizontal
        row.spacing = 8
        prompt.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        prompt.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let rowContainer = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        rowContainer.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: rowContainer.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: rowContainer.trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: rowContainer.topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: rowContainer.bottomAnchor, constant: -4),
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 80)
        ])
        let rootStack = NSStackView(views: [rowContainer])
        rootStack.orientation = .vertical
        rootStack.alignment = .width
        rootStack.spacing = 0
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            rootStack.topAnchor.constraint(equalTo: root.topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            rowContainer.heightAnchor.constraint(equalToConstant: 32)
        ])
        let outputHeader = NSStackView(views: [outputStatus, NSView(), closeOutputButton])
        outputHeader.orientation = .horizontal
        outputHeader.spacing = 8
        outputHeader.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        let outputContent = NSStackView(views: [outputHeader, outputScroll])
        outputContent.orientation = .vertical
        outputContent.alignment = .width
        outputContent.spacing = 4
        outputContent.edgeInsets = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        outputContent.translatesAutoresizingMaskIntoConstraints = false
        outputDrawer.addSubview(outputContent)
        NSLayoutConstraint.activate([
            outputContent.leadingAnchor.constraint(equalTo: outputDrawer.leadingAnchor),
            outputContent.trailingAnchor.constraint(equalTo: outputDrawer.trailingAnchor),
            outputContent.topAnchor.constraint(equalTo: outputDrawer.topAnchor),
            outputContent.bottomAnchor.constraint(equalTo: outputDrawer.bottomAnchor)
        ])
        outputDrawer.setAccessibilityIdentifier("command-output-drawer")
        view = root
        updatePrompt()
        outputStatus.isHidden = true
    }

    public private(set) var isOutputDrawerVisible = false
    public func setOutputDrawerVisible(_ visible: Bool) {
        guard visible || hasCommandOutput else { return }
        isOutputDrawerVisible = visible
        onOutputVisibilityChange?(visible)
    }

    @objc private func closeOutput() {
        isOutputDrawerVisible = false
        onOutputVisibilityChange?(false)
    }

    private func updatePrompt() { prompt.stringValue = "\(directory.path) ›"; prompt.toolTip = directory.path }
    public func setCurrentDirectory(_ url: URL) { directory = url.standardizedFileURL; updatePrompt() }
    public func setPrompt(_ text: String, shellUnavailableMessage: String? = nil) {
        prompt.stringValue = text
        prompt.toolTip = text
        self.shellUnavailableMessage = shellUnavailableMessage
        terminalButton.isEnabled = shellUnavailableMessage == nil
        field.placeholderString = shellUnavailableMessage ?? "Enter command"
    }
    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard let event = NSApp.currentEvent else {
            return handleTextInputCommand(commandSelector, modifiers: [])
        }
        return onRouteCommand?(event, .commandLine) ?? false
    }
    @discardableResult
    public func handleTextInputCommand(_ commandSelector: Selector, modifiers: NSEvent.ModifierFlags) -> Bool {
        let commandID: String
        switch NSStringFromSelector(commandSelector) {
        case "moveUp:": commandID = "commandLine.historyPrevious"
        case "moveDown:": commandID = "commandLine.historyNext"
        case "cancelOperation:": commandID = "commandLine.cancel"
        case "insertNewline:":
            let flags = modifiers.intersection(.deviceIndependentFlagsMask)
            if flags.contains([.control, .shift]) { commandID = "commandLine.insertCurrentPath" }
            else if flags.contains(.control) || flags.contains(.command) { commandID = "commandLine.insertCurrentName" }
            else { commandID = "commandLine.execute" }
        default: return false
        }
        return onInvokeCommand?(CommandID(commandID)) ?? false
    }
    public func submit(_ command: String) {
        field.stringValue = command
        _ = onInvokeCommand?(CommandID("commandLine.execute"))
    }
    func goToPreviousCommand() { moveHistory(-1) }
    func goToNextCommand() { moveHistory(1) }
    func executeCommandLine() { executeCurrent() }
    func insertCurrentFileName() { insertCurrent(fullPath: false) }
    func insertCurrentFilePath() { insertCurrent(fullPath: true) }
    func cancelCommandLine() { onCancel?() }
    public func insertText(_ text: String) {
        guard isViewLoaded else { return }
        if let editor = field.currentEditor() { editor.insertText(text) }
        else { field.insertText(text) }
    }
    public func focusCommandLine() { _ = view; view.window?.makeFirstResponder(field) }

    public func setCommandStatus(_ message: String) { presentUnavailableShell(message) }
    private func moveHistory(_ direction: Int) {
        if history.commands.isEmpty { return }
        if direction < 0 { historyIndex = min((historyIndex ?? -1) + 1, history.commands.count - 1) }
        else { historyIndex = max((historyIndex ?? history.commands.count) - 1, 0) }
        field.stringValue = history.commands[historyIndex!]; field.currentEditor()?.moveToEndOfDocument(nil)
    }
    private func executeCurrent() {
        let command = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines); guard !command.isEmpty else { return }
        history.add(command); historyIndex = nil; field.stringValue = ""
        if onCommand?(command) == true { return }
        switch CommandLineInterpreter.parse(command, currentDirectory: directory) {
        case .changeDirectory(let url): onChangeDirectory?(url)
        case .openItem(let url): onOpen?(url)
        case .runShell(let shell, let workingDirectory):
            if terminalButton.state == .on { openInTerminal(workingDirectory, command: shell) }
            else if let message = shellUnavailableMessage { presentUnavailableShell(message) }
            else { runShell(shell, at: workingDirectory) }
        }
    }
    private func runShell(_ command: String, at workingDirectory: URL) {
        shellTask?.cancel()
        executionGeneration += 1
        let generation = executionGeneration
        stopButton.isHidden = false
        outputStatus.stringValue = ""
        outputStatus.isHidden = true
        outputView.textStorage?.setAttributedString(NSAttributedString(string: "Running…\n", attributes: [.foregroundColor: NSColor.secondaryLabelColor]))
        setOutputDrawerVisible(true)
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
    @objc private func stopExecution() { shellTask?.cancel(); outputStatus.stringValue = "Stopping…"; outputStatus.isHidden = false }
    private func openInTerminal(_ directory: URL, command: String) {
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app", isDirectory: true)
        let commandFile = FileManager.default.temporaryDirectory.appendingPathComponent("wscommander-command-\(UUID().uuidString).command")
        let script = "#!/bin/zsh\ntrap 'rm -f -- \"$0\"' EXIT\ncd -- \(Self.shellQuote(directory.path)) || exit $?\n\(command)\nstatus=$?\nexit \"$status\"\n"
        let data = Data(script.utf8)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try data.write(to: commandFile, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: commandFile.path)
                NSWorkspace.shared.open([commandFile], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                    guard let error else { return }
                    try? FileManager.default.removeItem(at: commandFile)
                    DispatchQueue.main.async { self?.presentUnavailableShell("Could not open Terminal: \(error.localizedDescription)") }
                }
            } catch {
                try? FileManager.default.removeItem(at: commandFile)
                DispatchQueue.main.async { self?.presentUnavailableShell("Could not prepare Terminal command: \(error.localizedDescription)") }
            }
        }

        outputStatus.stringValue = "Sent command to Terminal."
        outputStatus.isHidden = false
        setOutputDrawerVisible(true)
    }
    private func presentUnavailableShell(_ message: String) {
        outputStatus.stringValue = message
        outputStatus.isHidden = false
        setOutputDrawerVisible(true)
    }
    private func insertCurrent(fullPath: Bool) {
        guard let url = currentFilePathProvider?() else { return }
        let value = fullPath ? url.path : (currentFileNameProvider?() ?? url.lastPathComponent)
        insertText(Self.shellQuote(value))
    }
    private static func shellQuote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

