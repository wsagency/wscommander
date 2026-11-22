import AppKit
import WscommanderCore

/// Asks where F5/F6 should copy or move the selection.
///
/// The sheet stays open while `submit` reports an error, so a mistyped destination can be corrected in place.
/// Return confirms (after committing any input-method composition) and Escape cancels.
@MainActor
final class TransferDestinationSheet: NSObject, NSTextFieldDelegate {
    enum Action {
        case confirm
        case queue
    }

    private enum Submission {
        case invalid(String)
        case accepted(afterDismissal: (() -> Void)? = nil)
    }

    private let panel: NSWindow
    private let field: NSTextField
    private let errorLabel: NSTextField
    private let allowsQueue: Bool
    private let prepare: (String, Action) -> Submission
    private var afterDismissal: (() -> Void)?

    /// Presents the sheet; `submit` receives the typed destination and returns an error message, or `nil` to close.
    static func present(on window: NSWindow, message: String, confirmTitle: String, text: String,
                        selection: NSRange, submit: @escaping (String) -> String?) {
        present(on: window, message: message, confirmTitle: confirmTitle, text: text, selection: selection,
                allowsQueue: false) { input, _ in
            if let message = submit(input) { return .invalid(message) }
            return .accepted()
        }
    }

    /// Enables F2/Queue. Copy/Move and Queue both call `resolve` with the edited text. A thrown error
    /// stays inline. `submit` receives the validated destination and chosen action after the sheet detaches.
    static func present(on window: NSWindow, message: String, confirmTitle: String, text: String,
                        selection: NSRange, resolve: @escaping (String) throws -> TransferDestination,
                        submit: @escaping (TransferDestination, Action) -> Void) {
        present(on: window, message: message, confirmTitle: confirmTitle, text: text, selection: selection,
                allowsQueue: true) { input, action in
            do {
                let destination = try resolve(input)
                return .accepted { submit(destination, action) }
            } catch {
                return .invalid(error.localizedDescription)
            }
        }
    }

    private static func present(on window: NSWindow, message: String, confirmTitle: String, text: String,
                                selection: NSRange, allowsQueue: Bool, prepare: @escaping (String, Action) -> Submission) {
        let sheet = TransferDestinationSheet(message: message, confirmTitle: confirmTitle, text: text,
                                             allowsQueue: allowsQueue, prepare: prepare)
        window.beginTransferSheet(sheet.panel, onF2: { [weak sheet] in sheet?.queue(nil) }) {
            sheet.afterDismissal?()
        }
        sheet.panel.makeFirstResponder(sheet.field)
        sheet.field.currentEditor()?.selectedRange = selection
    }

    private init(message: String, confirmTitle: String, text: String, allowsQueue: Bool,
                 prepare: @escaping (String, Action) -> Submission) {
        self.allowsQueue = allowsQueue
        self.prepare = prepare
        panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 160),
                         styleMask: [.titled], backing: .buffered, defer: false)
        field = NSTextField(string: text)
        field.setAccessibilityIdentifier("transfer-destination-field")
        field.setAccessibilityLabel(String(localized: "Destination", comment: "Accessibility label for the copy/move destination field."))
        field.lineBreakMode = .byTruncatingHead
        field.cell?.usesSingleLineMode = true
        errorLabel = NSTextField(wrappingLabelWithString: "")
        errorLabel.setAccessibilityIdentifier("transfer-destination-error")
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true
        super.init()
        // Return and Escape are handled as field-editor commands, never as an end-editing action,
        // so focus leaving the field cannot submit the destination.
        field.delegate = self

        let messageLabel = NSTextField(labelWithString: message)
        messageLabel.setAccessibilityIdentifier("transfer-destination-message")
        messageLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        messageLabel.lineBreakMode = .byTruncatingMiddle
        let hint = NSTextField(wrappingLabelWithString: String(
            localized: "Relative paths start in the source folder. End a path with / to target a folder.",
            comment: "Hint below the copy/move destination field."
        ))
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor
        let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancel(_:)))
        cancel.setAccessibilityIdentifier("transfer-destination-cancel")
        cancel.keyEquivalent = "\u{1b}"
        let confirm = NSButton(title: confirmTitle, target: self, action: #selector(confirm(_:)))
        confirm.setAccessibilityIdentifier("transfer-destination-confirm")
        confirm.keyEquivalent = "\r"
        var buttonViews: [NSView] = [NSView()]
        if allowsQueue {
            let queue = NSButton(title: transferQueueTitle, target: self, action: #selector(queue(_:)))
            queue.setAccessibilityIdentifier("transfer-destination-queue")
            buttonViews.append(queue)
        }
        let buttons = NSStackView(views: buttonViews + [cancel, confirm])
        buttons.orientation = .horizontal
        let stack = NSStackView(views: [messageLabel, field, hint, errorLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 520),
            field.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            hint.widthAnchor.constraint(equalTo: field.widthAnchor),
            errorLabel.widthAnchor.constraint(equalTo: field.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: field.widthAnchor)
        ])
        panel.contentView = content
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)): confirm(nil)
        case #selector(NSResponder.cancelOperation(_:)): cancel(nil)
        default: return false
        }
        return true
    }

    @objc private func confirm(_ sender: Any?) { submitDestination(.confirm) }

    @objc private func queue(_ sender: Any?) {
        guard allowsQueue else { return }
        submitDestination(.queue)
    }

    private func submitDestination(_ action: Action) {
        guard panel.sheetParent?.attachedSheet === panel else { return }
        if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() {
            // The first Return or F2 during composition commits the marked text.
            editor.unmarkText()
            return
        }
        let input = field.currentEditor()?.string ?? field.stringValue
        switch prepare(input, action) {
        case .invalid(let message):
            errorLabel.stringValue = message
            errorLabel.isHidden = false
            panel.makeFirstResponder(field)
        case .accepted(let afterDismissal):
            self.afterDismissal = afterDismissal
            close()
        }
    }

    @objc private func cancel(_ sender: Any?) { close() }

    private func close() {
        panel.sheetParent?.endSheet(panel)
    }
}

/// A reusable presentation of foreground copy or move progress. The caller retains it and supplies
/// progress and action callbacks on the main actor. Cancel and Queue report the user's intent.
@MainActor
final class TransferProgressSheet: NSObject {
    private let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 176),
                                 styleMask: [.titled], backing: .buffered, defer: false)
    private let item = NSTextField(labelWithString: "")
    private let counts = NSTextField(labelWithString: "")
    private let indicator = NSProgressIndicator()
    private let onCancel: () -> Void
    private let onQueue: () -> Void

    init(onCancel: @escaping () -> Void, onQueue: @escaping () -> Void) {
        self.onCancel = onCancel
        self.onQueue = onQueue
        super.init()

        let title = NSTextField(labelWithString: String(localized: "Copy or move in progress"))
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        title.setAccessibilityIdentifier("transfer-progress-title")
        item.cell?.usesSingleLineMode = true
        item.lineBreakMode = .byTruncatingMiddle
        item.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        item.setAccessibilityIdentifier("transfer-progress-item")
        counts.textColor = .secondaryLabelColor
        counts.setAccessibilityIdentifier("transfer-progress-counts")
        indicator.style = .bar
        indicator.maxValue = 1
        indicator.setAccessibilityLabel(String(localized: "Progress"))
        indicator.setAccessibilityIdentifier("transfer-progress-indicator")

        let queue = NSButton(title: transferQueueTitle, target: self, action: #selector(queue(_:)))
        queue.setAccessibilityIdentifier("transfer-progress-queue")
        let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancel(_:)))
        cancel.setAccessibilityIdentifier("transfer-progress-cancel")
        cancel.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [NSView(), queue, cancel])
        let stack = NSStackView(views: [title, item, indicator, counts, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: panel.frame.width),
            item.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            indicator.widthAnchor.constraint(equalTo: item.widthAnchor),
            counts.widthAnchor.constraint(equalTo: item.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: item.widthAnchor)
        ])
        panel.contentView = content
        update(FileOperationProgress(completedItems: 0, totalItems: 0, currentPath: nil, bytesCopied: 0))
    }

    /// Updates the displayed snapshot, including while the sheet is dismissed for a conflict.
    func update(_ progress: FileOperationProgress) {
        item.stringValue = progress.currentPath ?? ""
        item.toolTip = progress.currentPath
        counts.stringValue = String.localizedStringWithFormat(
            String(localized: "%1$lld of %2$lld items completed · %3$@"),
            Int64(progress.completedItems), Int64(progress.totalItems),
            ByteCountFormatter.string(fromByteCount: progress.bytesCopied, countStyle: .file)
        )
        let isIndeterminate = progress.totalItems <= 0
        if indicator.isIndeterminate != isIndeterminate {
            indicator.stopAnimation(nil)
            indicator.isIndeterminate = isIndeterminate
            if isIndeterminate, panel.sheetParent != nil { indicator.startAnimation(nil) }
        }
        if !isIndeterminate {
            indicator.doubleValue = min(1, max(0, Double(progress.completedItems) / Double(progress.totalItems)))
        }
    }

    /// Presents the latest snapshot if both the sheet and its host are free. Call again after a conflict ends.
    @discardableResult
    func present(on window: NSWindow) -> Bool {
        guard panel.sheetParent == nil, window.attachedSheet == nil else { return false }
        window.beginTransferSheet(panel, onF2: { [weak self] in self?.queue(nil) }) { [self] in
            if panel.sheetParent == nil { indicator.stopAnimation(nil) }
        }
        if indicator.isIndeterminate { indicator.startAnimation(nil) }
        return true
    }

    /// Detaches the sheet for a conflict or to finish presenting progress. Only user input invokes the callbacks.
    func dismiss() { panel.sheetParent?.endSheet(panel) }

    @objc private func cancel(_ sender: Any?) { onCancel() }
    @objc private func queue(_ sender: Any?) { onQueue() }
}

@MainActor
private var transferQueueTitle: String {
    String(localized: "Queue (F2)", comment: "Action on copy and move sheets to continue the transfer through the queue.")
}

private extension NSWindow {
    func beginTransferSheet(_ sheet: NSWindow, onF2: @escaping () -> Void, completion: @escaping () -> Void) {
        let keys = TransferSheetKeys.shared
        let sheetID = ObjectIdentifier(sheet)
        let registration = UUID()
        keys.actions[sheetID] = (registration, onF2)
        beginSheet(sheet) { _ in
            if keys.actions[sheetID]?.registration == registration {
                keys.actions.removeValue(forKey: sheetID)
                // AppKit can still report a sheet parent during completion. Order out before notifying the caller.
                sheet.orderOut(nil)
            }
            completion()
        }
    }
}

@MainActor
private final class TransferSheetKeys {
    static let shared = TransferSheetKeys()
    var actions: [ObjectIdentifier: (registration: UUID, onF2: () -> Void)] = [:]
    private var ownsF2Press = false

    private init() {
        // Keep one monitor for the app so a press can outlive the sheet that handled it.
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.handle(event) == true }
            return handled ? nil : event
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard event.keyCode == 120 else { return false }
        if event.type == .keyUp {
            defer { ownsF2Press = false }
            return ownsF2Press
        }
        // Repeats from a sheet's press can reach a different window or carry different modifiers.
        if event.isARepeat && ownsF2Press { return true }
        if !event.isARepeat { ownsF2Press = false }
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              let target = event.window ?? NSApp.keyWindow else { return false }
        let sheet = target.attachedSheet ?? target
        guard sheet.sheetParent?.attachedSheet === sheet, sheet.attachedSheet == nil,
              let action = actions[ObjectIdentifier(sheet)] else { return false }
        if !event.isARepeat {
            ownsF2Press = true
            action.onF2()
        }
        return true
    }
}
