import AppKit
import WscommanderCore

@MainActor
public final class CommandLineBarViewController: NSViewController, NSTextFieldDelegate {
    private let field = NSTextField(frame: .zero)
    private let prompt = NSTextField(labelWithString: "")
    private let terminalButton = NSButton(checkboxWithTitle: String(localized: "Run in Terminal", comment: "Run the command in the selected terminal application."), target: nil, action: nil)
    private let stopButton = NSButton(title: String(localized: "Stop", comment: "Stop a running command."), target: nil, action: nil)
    private let closeOutputButton = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "Close command output", comment: "Accessibility description for closing command output.")) ?? NSImage(), target: nil, action: nil)
    private let outputView = NSTextView(frame: .zero)
    private let outputScroll = NSScrollView()
    private let outputStatus = NSTextField(labelWithString: "")
    private let outputDrawer = NSView()
    private var history = CommandLineHistory()
    private var historyIndex: Int?
    private var directory: URL
    private let applicationLauncher: any ExternalApplicationLaunching
    private var shellTask: Task<Void, Never>?
    private var executionGeneration = 0
    private var directCopyRunning = false
    private var pendingCommandOutput = Data()
    public var onChangeDirectory: ((URL) -> Void)?
    public var onOpen: ((URL) -> Void)?
    public var currentFileNameProvider: (() -> String?)?
    public var currentFilePathProvider: (() -> URL?)?
    public var onCommand: ((String) -> Bool)?
    public var onRouteCommand: ((NSEvent, BindingScope) -> Bool)?
    public var onInvokeCommand: ((CommandID) -> Bool)?
    public var onCancel: (() -> Void)?
    public var onOutputVisibilityChange: ((Bool) -> Void)?
    var terminalBundleIdentifierProvider: (() -> String?)?
    private var shellUnavailableMessage: String?

    public var outputDrawerView: NSView {
        _ = view
        return outputDrawer
    }
    public var hasCommandOutput: Bool { !outputView.string.isEmpty || !outputStatus.stringValue.isEmpty }
    public var focusField: NSView { field }

    public init(directory: URL, applicationLauncher: any ExternalApplicationLaunching) {
        self.directory = directory.standardizedFileURL
        self.applicationLauncher = applicationLauncher
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    public override func loadView() {
        let root = NSView()
        prompt.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        prompt.setAccessibilityLabel(String(localized: "Current directory", comment: "Accessibility label for the current directory path."))
        prompt.cell?.lineBreakMode = .byTruncatingHead
        field.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        field.placeholderString = String(localized: "Enter command", comment: "Placeholder for the command line input.")
        field.setAccessibilityLabel(String(localized: "Command line", comment: "Accessibility label for the command line input."))
        field.setAccessibilityHelp(String(localized: "Enter command", comment: "Help for entering a shell or internal command."))
        field.setAccessibilityIdentifier("command-line-input")
        field.delegate = self
        terminalButton.setAccessibilityLabel(String(localized: "Run shell command in Terminal", comment: "Accessibility label for running a shell command in Terminal."))
        terminalButton.setAccessibilityIdentifier("command-line-terminal-toggle")
        stopButton.target = self
        stopButton.action = #selector(stopExecution)
        stopButton.isHidden = true
        stopButton.setAccessibilityLabel(String(localized: "Stop command", comment: "Accessibility label for stopping a running command."))
        closeOutputButton.target = self
        closeOutputButton.action = #selector(closeOutput)
        closeOutputButton.bezelStyle = .toolbar
        closeOutputButton.setAccessibilityLabel(String(localized: "Close command output", comment: "Accessibility label for closing the command output panel."))
        outputView.isEditable = false
        outputView.isSelectable = true
        outputView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        outputView.setAccessibilityLabel(String(localized: "Command output", comment: "Accessibility label for command output."))
        outputView.setAccessibilityIdentifier("command-output-text")
        outputDrawer.setAccessibilityElement(true)
        outputDrawer.setAccessibilityRole(.group)
        outputDrawer.setAccessibilityLabel(String(localized: "Command output panel", comment: "Accessibility label for the command output drawer."))
        outputStatus.setAccessibilityLabel(String(localized: "Command status", comment: "Accessibility label for command execution status."))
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
        field.nextKeyView = terminalButton
        terminalButton.nextKeyView = stopButton
        stopButton.nextKeyView = closeOutputButton
        closeOutputButton.nextKeyView = field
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
        field.placeholderString = shellUnavailableMessage ?? String(localized: "Enter command", comment: "Fallback placeholder for the command line input.")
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
        let action = onCommand?(command) == true ? nil : CommandLineInterpreter.parse(command, currentDirectory: directory)
        if directCopyRunning, terminalButton.state != .on, shellUnavailableMessage == nil, case .runShell? = action {
            presentUnavailableShell(String(localized: "Direct Copy is running. Wait or click Stop before running this command."))
            return
        }
        history.add(command); historyIndex = nil; field.stringValue = ""
        guard let action else { return }
        switch action {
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
        runCommand(workingDirectory: workingDirectory, executable: "/bin/zsh", arguments: ["-lc", command])
    }

    func runDirectCopy(routePath: String, selection: UserCommandParameters, onFinished: @escaping () -> Void) {
        guard shellTask == nil else {
            presentUnavailableShell(String(localized: "A command is running. Wait or click Stop before starting Direct Copy."))
            return
        }
        guard let source = selection.sourcePath, let target = selection.targetPath,
              !selection.selectedPaths.isEmpty else { return }
        let route = (routePath as NSString).expandingTildeInPath
        guard route.hasPrefix("/"),
              let helper = Bundle.main.url(forResource: "wsc-direct-copy", withExtension: nil, subdirectory: "bin") else {
            setCommandStatus(String(localized: "Direct Copy needs an absolute route path and the bundled helper."))
            return
        }
        let perlEnvironment = ["PERL5OPT", "PERL5LIB", "PERLLIB", "PERL_UNICODE", "PERLIO"].flatMap { ["-u", $0] }
        runCommand(workingDirectory: FileManager.default.homeDirectoryForCurrentUser,
                   executable: "/usr/bin/env",
                   arguments: perlEnvironment + ["/usr/bin/perl", helper.path, route, source, target] + selection.selectedPaths,
                   directCopy: true, onFinished: onFinished)
    }

    func cancelDirectCopy() {
        if directCopyRunning { shellTask?.cancel() }
    }

    private func runCommand(workingDirectory: URL, executable: String, arguments: [String],
                            directCopy: Bool = false, onFinished: (() -> Void)? = nil) {
        executionGeneration += 1
        let generation = executionGeneration
        directCopyRunning = directCopy
        pendingCommandOutput = Data()
        stopButton.isHidden = false
        outputStatus.stringValue = ""
        outputStatus.isHidden = true
        field.nextKeyView = terminalButton
        terminalButton.nextKeyView = stopButton
        stopButton.nextKeyView = closeOutputButton
        closeOutputButton.nextKeyView = field
        let running = directCopy ? String(localized: "Checking the Direct Copy route and connecting to the source Mac…\n")
            : String(localized: "Running…\n", comment: "Status shown while a command is running.")
        outputView.textStorage?.setAttributedString(NSAttributedString(string: running, attributes: [.foregroundColor: NSColor.secondaryLabelColor]))
        setOutputDrawerVisible(true)
        let stream: (@Sendable (Data) -> Void)?
        if directCopy {
            stream = { [weak self] data in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.executionGeneration == generation, self.directCopyRunning else { return }
                    self.pendingCommandOutput.append(data)
                    guard let end = self.pendingCommandOutput.lastIndex(of: 0x0A) else { return }
                    self.appendOutput(String(decoding: self.pendingCommandOutput[...end], as: UTF8.self), color: .labelColor)
                    self.pendingCommandOutput.removeSubrange(...end)
                }
            }
        } else {
            stream = nil
        }
        shellTask = Task { [weak self] in
            @MainActor func finish(_ controller: CommandLineBarViewController) {
                controller.outputStatus.isHidden = false
                controller.stopButton.isHidden = true
                controller.shellTask = nil
                controller.directCopyRunning = false
                controller.pendingCommandOutput = Data()
                controller.announceOutputStatus()
                onFinished?()
            }
            do {
                let result = try await CommandLineInterpreter.executeProgram(executable: executable, arguments: arguments,
                    workingDirectory: workingDirectory, onStandardOutput: stream)
                guard let self, self.executionGeneration == generation else { return }
                if directCopy { self.outputView.textStorage?.setAttributedString(NSAttributedString(string: "")) }
                self.appendOutput(result.standardOutput, color: .labelColor)
                self.appendOutput(result.standardError, color: .systemRed)
                let suffix = result.outputTruncated ? String(localized: " — output truncated", comment: "Suffix after a command exit status when output was truncated.") : ""
                if directCopy {
                    let outcome = result.exitStatus == 0 ? String(localized: "Direct Copy complete") : String(localized: "Direct Copy failed")
                    self.outputStatus.stringValue = outcome + suffix
                } else {
                    self.outputStatus.stringValue = String(localized: "Exit status: \(result.exitStatus)\(result.timedOut ? String(localized: " (timed out)", comment: "Suffix after a command exit status when the command timed out.") : "")\(suffix)", comment: "Command result status, including the exit code and optional timeout or output truncation.")
                }
                finish(self)
            } catch is CancellationError {
                guard let self, self.executionGeneration == generation else { return }
                self.outputStatus.stringValue = directCopy ? String(localized: "Direct Copy stop requested")
                    : String(localized: "Stopped", comment: "Status shown after a command is stopped.")
                if directCopy {
                    self.appendOutput(String(localized: "Direct Copy cancellation requested. Check the destination for completed or incomplete files."), color: .systemRed)
                }
                finish(self)
            } catch {
                guard let self, self.executionGeneration == generation else { return }
                self.appendOutput(error.localizedDescription, color: .systemRed)
                self.outputStatus.stringValue = String(localized: "Command failed", comment: "Status shown when a command fails.")
                finish(self)
            }
        }
    }
    private func appendOutput(_ text: String, color: NSColor) {
        guard !text.isEmpty else { return }
        let addition = NSAttributedString(string: text + (text.hasSuffix("\n") ? "" : "\n"), attributes: [.foregroundColor: color])
        outputView.textStorage?.append(addition); outputView.scrollToEndOfDocument(nil)
    }
    @objc private func stopExecution() { shellTask?.cancel(); outputStatus.stringValue = String(localized: "Stopping…", comment: "Status shown while a command is stopping."); outputStatus.isHidden = false }
    private func openInTerminal(_ directory: URL, command: String) {
        guard let bundleIdentifier = terminalBundleIdentifierProvider?(), !bundleIdentifier.isEmpty else {
            presentUnavailableShell(String(localized: "Choose a terminal application in Settings.", comment: "Instruction shown when no terminal application is configured."))
            return
        }
        applicationLauncher.openTerminalCommand(directory: directory, command: command,
                                                bundleIdentifier: bundleIdentifier) { [weak self] error in
            guard let error else { return }
            DispatchQueue.main.async { self?.presentUnavailableShell(String(localized: "Could not open terminal: \(error.localizedDescription)", comment: "Error shown when opening the selected terminal application fails.")) }
        }

        outputStatus.stringValue = String(localized: "Sent command to Terminal.", comment: "Status shown after sending a command to Terminal.")
        outputStatus.isHidden = false
        setOutputDrawerVisible(true)
        announceOutputStatus()
    }
    private func presentUnavailableShell(_ message: String) {
        outputStatus.stringValue = message
        outputStatus.isHidden = false
        setOutputDrawerVisible(true)
        announceOutputStatus()
    }
    private func announceOutputStatus() {
        NSAccessibility.post(element: outputStatus, notification: .announcementRequested, userInfo: [.announcement: outputStatus.stringValue, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
    private func insertCurrent(fullPath: Bool) {
        guard let url = currentFilePathProvider?() else { return }
        let value = fullPath ? url.path : (currentFileNameProvider?() ?? url.lastPathComponent)
        insertText(Self.shellQuote(value))
    }
    private static func shellQuote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

