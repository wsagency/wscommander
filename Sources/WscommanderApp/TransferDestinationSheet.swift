import AppKit

/// Edits the destination for a transfer or the new name for a single rename.
///
/// The sheet stays open while `submit` reports an error, so a mistyped destination can be corrected in place.
/// Return confirms (after committing any input-method composition) and Escape cancels.
@MainActor
final class TransferDestinationSheet: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private static var presented: TransferDestinationSheet?

    private let panel: NSWindow
    private let field: NSTextField
    private let errorLabel: NSTextField
    private let submit: (String) -> String?
    private var initialSelection: NSRange?

    /// Presents the sheet; `submit` receives the typed destination and returns an error message, or `nil` to close.
    static func present(on window: NSWindow, message: String, confirmTitle: String, text: String,
                        selection: NSRange, isRename: Bool = false, submit: @escaping (String) -> String?) {
        let sheet = TransferDestinationSheet(message: message, confirmTitle: confirmTitle, text: text,
                                             isRename: isRename, submit: submit)
        sheet.initialSelection = selection
        let beginsImmediately = window.attachedSheet == nil
        presented = sheet
        window.beginSheet(sheet.panel) { _ in
            if presented === sheet { presented = nil }
        }
        if beginsImmediately { sheet.selectInitialText() }
    }

    private init(message: String, confirmTitle: String, text: String, isRename: Bool, submit: @escaping (String) -> String?) {
        self.submit = submit
        panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 160),
                         styleMask: [.titled], backing: .buffered, defer: false)
        field = NSTextField(string: text)
        field.setAccessibilityIdentifier("transfer-destination-field")
        field.setAccessibilityLabel(isRename ? String(localized: "Name")
            : String(localized: "Destination", comment: "Accessibility label for the copy/move destination field."))
        field.lineBreakMode = .byTruncatingHead
        field.cell?.usesSingleLineMode = true
        errorLabel = NSTextField(wrappingLabelWithString: "")
        errorLabel.setAccessibilityIdentifier("transfer-destination-error")
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true
        super.init()
        panel.delegate = self
        panel.initialFirstResponder = field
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
        let buttons = NSStackView(views: [NSView(), cancel, confirm])
        buttons.orientation = .horizontal
        let stack = NSStackView(views: isRename ? [messageLabel, field, errorLabel, buttons]
                                               : [messageLabel, field, hint, errorLabel, buttons])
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
            errorLabel.widthAnchor.constraint(equalTo: field.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: field.widthAnchor)
        ])
        if !isRename { hint.widthAnchor.constraint(equalTo: field.widthAnchor).isActive = true }
        panel.contentView = content
    }

    func windowDidBecomeKey(_ notification: Notification) { selectInitialText() }

    private func selectInitialText() {
        guard let initialSelection else { return }
        panel.makeFirstResponder(field)
        guard let editor = field.currentEditor() else { return }
        editor.selectedRange = initialSelection
        self.initialSelection = nil
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)) where textView.hasMarkedText():
            // Return during an input-method composition commits the composed text; it never confirms.
            textView.unmarkText()
        case #selector(NSResponder.insertNewline(_:)): confirm(nil)
        case #selector(NSResponder.cancelOperation(_:)): cancel(nil)
        default: return false
        }
        return true
    }

    @objc private func confirm(_ sender: Any?) {
        if let message = submit(field.stringValue) {
            errorLabel.stringValue = message
            errorLabel.isHidden = false
            panel.makeFirstResponder(field)
            return
        }
        close()
    }

    @objc private func cancel(_ sender: Any?) { close() }

    private func close() {
        panel.sheetParent?.endSheet(panel)
        panel.orderOut(nil)
    }
}
