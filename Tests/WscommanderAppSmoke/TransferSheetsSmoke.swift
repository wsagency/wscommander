import AppKit
import WscommanderCore

@MainActor
func runTransferSheetsSmoke(home: URL) throws {
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    application.finishLaunching()

    let language = ProcessInfo.processInfo.environment["WSCOMMANDER_SMOKE_LANGUAGE"] ?? "en"
    let isCroatian = language == "hr"
    let queueTitle = isCroatian ? "Stavi u red čekanja (F2)" : "Queue (F2)"
    let cancelTitle = isCroatian ? "Odustani" : "Cancel"
    let copyTitle = isCroatian ? "Kopiraj" : "Copy"
    var renames = 0
    var refreshes = 0
    var driveMenuRequests = 0
    let settings = SettingsCoordinator(url: home.appendingPathComponent("settings.json"))
    let registry = try CommandRegistry(definitions: BuiltInCommands.definitions)
    let dispatcher = CommandDispatcher(registry: registry, settings: settings) {
        CommandAvailabilityContext(locationKind: .local, capabilities: [.rename], selectionCount: 1)
    }
    dispatcher.register("file.rename") { _ in renames += 1 }
    dispatcher.register("navigation.refresh") { _ in refreshes += 1 }
    dispatcher.register("pane.rightVolumeMenu") { _ in driveMenuRequests += 1 }
    let menuBuilder = CommandMenuBuilder(registry: registry, dispatcher: dispatcher)
    application.mainMenu = menuBuilder.buildMainMenu()
    defer { application.mainMenu = nil }

    let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 360),
                          styleMask: [.titled], backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    let pane = CommanderTableView()
    pane.onRouteCommand = { dispatcher.route($0, scope: .pane) }
    parent.contentView = pane
    parent.makeKeyAndOrderFront(nil)
    parent.makeFirstResponder(pane)
    defer { parent.orderOut(nil) }

    func sendKey(_ characters: String, code: UInt16, in window: NSWindow, type: NSEvent.EventType = .keyDown,
                 modifiers: NSEvent.ModifierFlags = [], repeatKey: Bool = false) {
        let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: characters,
                                     charactersIgnoringModifiers: characters, isARepeat: repeatKey, keyCode: code)!
        application.sendEvent(event)
    }
    func f2(in window: NSWindow, modifiers: NSEvent.ModifierFlags = [], repeatKey: Bool = false) {
        sendKey("\u{f705}", code: 120, in: window, modifiers: modifiers, repeatKey: repeatKey)
    }
    func releaseF2(in window: NSWindow) { sendKey("\u{f705}", code: 120, in: window, type: .keyUp) }
    func openSheet() throws -> NSWindow {
        try waitForTransferSheet("a visible sheet") { parent.attachedSheet?.isVisible == true }
        return parent.attachedSheet!
    }
    func waitForDismissal() throws {
        try waitForTransferSheet("sheet dismissal") { parent.attachedSheet == nil }
    }

    f2(in: parent)
    releaseF2(in: parent)
    try checkTransferSheet(renames == 1, "F2 did not reach Rename with the pane active.")

    // A legacy caller can confirm the original field selection with Return.
    let text = "missing/"
    let selection = NSRange(location: 0, length: text.utf16.count)
    var legacyInput: String?
    TransferDestinationSheet.present(on: parent, message: "Destination", confirmTitle: String(localized: "Copy"),
                                     text: text, selection: selection) { legacyInput = $0; return nil }
    var sheet = try openSheet()
    let legacyContent = sheet.contentView!
    try checkTransferSheet(transferSheetView(in: legacyContent, id: "transfer-destination-queue") == nil,
                           "Queue was exposed to a legacy caller.")
    let legacyField: NSTextField = try visibleTransferControl("transfer-destination-field", in: sheet)
    try checkTransferSheet(legacyField.currentEditor()?.selectedRange == selection, "Destination did not select the initial range.")
    f2(in: parent)
    releaseF2(in: sheet)
    try checkTransferSheet(legacyInput == nil && renames == 1, "Legacy sheet leaked F2 or submitted a destination.")
    sendKey("\r", code: 36, in: sheet)
    try waitForDismissal()
    try checkTransferSheet(legacyInput == text, "Return did not confirm the legacy destination.")

    let source = home.appendingPathComponent("source.txt")
    try Data().write(to: source)
    let destination = home.appendingPathComponent("target", isDirectory: true)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
    var inputs: [String] = []
    var actions: [TransferDestinationSheet.Action] = []
    var accepted: [TransferDestination] = []
    var submittedWhileAttached = false
    func presentDestination(_ text: String) {
        TransferDestinationSheet.present(on: parent, message: "Destination", confirmTitle: String(localized: "Copy"),
                                         text: text, selection: NSRange(location: 0, length: text.utf16.count),
                                         resolve: { input in
            inputs.append(input)
            return try TransferDestinationResolver.resolve(input, sources: [source], relativeTo: home, homeDirectory: home)
        }) { destination, action in
            submittedWhileAttached = submittedWhileAttached || parent.attachedSheet != nil
            accepted.append(destination)
            actions.append(action)
        }
    }
    presentDestination(text)
    sheet = try openSheet()
    let field: NSTextField = try visibleTransferControl("transfer-destination-field", in: sheet)
    let confirm: NSButton = try visibleTransferControl("transfer-destination-confirm", in: sheet)
    let cancelDestination: NSButton = try visibleTransferControl("transfer-destination-cancel", in: sheet)
    let queueDestination: NSButton = try visibleTransferControl("transfer-destination-queue", in: sheet)
    try checkTransferSheet(confirm.title == copyTitle && cancelDestination.title == cancelTitle
                           && queueDestination.title == queueTitle, "Destination button titles do not match \(language).")
    f2(in: sheet, modifiers: [.shift, .function])
    releaseF2(in: sheet)
    f2(in: sheet, repeatKey: true)
    try checkTransferSheet(inputs.isEmpty, "Modified or repeated F2 queued a destination.")
    f2(in: parent, modifiers: .function)
    releaseF2(in: sheet)
    let error: NSTextField = try visibleTransferControl("transfer-destination-error", in: sheet)
    let validationText = error.stringValue
    sendKey("\r", code: 36, in: sheet)
    try checkTransferSheet(parent.attachedSheet === sheet && inputs == [text, text] && actions.isEmpty
                           && !validationText.isEmpty && error.stringValue == validationText,
                           "F2 and Return did not keep the same invalid destination and inline error.")
    _ = try visibleTransferControl("transfer-destination-queue", in: sheet) as NSButton
    guard let editor = field.currentEditor() as? NSTextView else {
        throw transferSheetFailure("Validation did not leave the field editor active.")
    }
    for (characters, code) in [("\r", UInt16(36)), ("\u{f705}", UInt16(120))] {
        editor.setMarkedText("target/", selectedRange: NSRange(location: 7, length: 0),
                             replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try checkTransferSheet(editor.hasMarkedText(), "Could not start a marked-text composition.")
        sendKey(characters, code: code, in: sheet)
        if code == 120 { releaseF2(in: sheet) }
        try checkTransferSheet(parent.attachedSheet === sheet && inputs.count == 2 && !editor.hasMarkedText()
                               && editor.string == "target/", "Return or F2 submitted or discarded marked text.")
    }
    f2(in: sheet)
    try waitForDismissal()
    try checkTransferSheet(actions == [.queue] && accepted == [.intoDirectory(destination)] && renames == 1,
                           "F2 failed to submit the edited path to Queue or leaked to Rename.")
    f2(in: parent, repeatKey: true)
    f2(in: parent, modifiers: .function, repeatKey: true)
    try checkTransferSheet(renames == 1, "Holding F2 reached Rename after the destination sheet closed.")
    releaseF2(in: parent)
    f2(in: parent)
    releaseF2(in: parent)
    try checkTransferSheet(renames == 2, "The next F2 press did not reach Rename after release.")
    presentDestination("target/")
    sheet = try openSheet()
    let queueButton: NSButton = try visibleTransferControl("transfer-destination-queue", in: sheet)
    queueButton.performClick(nil)
    try waitForDismissal()
    try checkTransferSheet(actions == [.queue, .queue] && accepted.count == 2, "Clicking Queue did not submit the destination.")
    presentDestination("target/")
    sheet = try openSheet()
    sendKey("\r", code: 36, in: sheet)
    try waitForDismissal()
    try checkTransferSheet(actions == [.queue, .queue, .confirm] && accepted.count == 3 && !submittedWhileAttached,
                           "Return did not confirm with Queue available, or submit ran before dismissal.")
    presentDestination("target/")
    sheet = try openSheet()
    sendKey("\u{1b}", code: 53, in: sheet)
    try waitForDismissal()
    try checkTransferSheet(inputs.count == 5 && accepted.count == 3, "Escape submitted the destination.")

    var cancelled = 0
    var queued = 0
    var dismissOnQueue: (() -> Void)?
    let progress = TransferProgressSheet(onCancel: { cancelled += 1 }, onQueue: {
        queued += 1
        dismissOnQueue?()
    })
    let initial = FileOperationProgress(completedItems: 1, totalItems: 4, currentPath: source.path,
                                        bytesCopied: 2_048, totalBytes: 16_384, completedBytes: 8_192)
    progress.update(initial)
    try checkTransferSheet(progress.present(on: parent), "The progress sheet could not attach to a free window.")
    sheet = try openSheet()
    let title: NSTextField = try visibleTransferControl("transfer-progress-title", in: sheet)
    let item: NSTextField = try visibleTransferControl("transfer-progress-item", in: sheet)
    let counts: NSTextField = try visibleTransferControl("transfer-progress-counts", in: sheet)
    let indicator: OperationProgressIndicator = try visibleTransferControl("transfer-progress-indicator", in: sheet)
    let queue: NSButton = try visibleTransferControl("transfer-progress-queue", in: sheet)
    let cancel: NSButton = try visibleTransferControl("transfer-progress-cancel", in: sheet)
    let progressTitle = isCroatian ? "Kopiranje ili premještanje u tijeku" : "Copy or move in progress"
    let expectedCounts = isCroatian ? "Dovršena je 1 od 4 stavke" : "1 of 4 items completed"
    let initialBytes = ByteCountFormatter.string(fromByteCount: initial.bytesCopied, countStyle: .file)
    try checkTransferSheet(title.stringValue == progressTitle && queue.title == queueTitle && cancel.title == cancelTitle
                           && item.stringValue == source.path && counts.stringValue == "\(expectedCounts) · \(initialBytes)"
                           && !indicator.isIndeterminate && indicator.doubleValue == 0.5,
                           "The progress sheet did not show localized controls, the item, counts and bytes (\(counts.stringValue)).")
    let savedSheetWidth = sheet.frame.width
    let longPath = home.path + "/" + String(repeating: "godišnji-izvještaj/資料/📁/", count: 70) + "datoteka.txt"
    func checkProgressLayout(in window: NSWindow, path: String) throws {
        let pathLabel: NSTextField = try visibleTransferControl("transfer-progress-item", in: window)
        _ = try visibleTransferControl("transfer-progress-queue", in: window) as NSButton
        _ = try visibleTransferControl("transfer-progress-cancel", in: window) as NSButton
        try checkTransferSheet(pathLabel.stringValue == path && pathLabel.toolTip == path,
                               "Progress path mismatch (label: \(pathLabel.stringValue == path), tooltip: \(pathLabel.toolTip == path)).")
        try checkTransferSheet(abs(window.frame.width - savedSheetWidth) <= 1,
                               "The long progress path widened the sheet from \(savedSheetWidth) to \(window.frame.width).")
    }
    progress.update(FileOperationProgress(completedItems: 1, totalItems: 4, currentPath: longPath, bytesCopied: 2_048))
    try checkProgressLayout(in: sheet, path: longPath)

    var reboundSettings = settings.settings
    reboundSettings.keyboard.bindings["file.rename"] = []
    reboundSettings.keyboard.bindings["navigation.refresh"] = [KeyBinding(key: .function(2), scope: .pane)]
    try settings.replace(with: reboundSettings, changedKeys: [.keyBindings])
    menuBuilder.refreshBindings()

    f2(in: parent, modifiers: .function)
    f2(in: sheet, repeatKey: true)
    releaseF2(in: sheet)
    try checkTransferSheet(queued == 1 && cancelled == 0 && renames == 2 && refreshes == 0,
                           "Progress F2 repeated or reached a pane command.")
    progress.dismiss()
    progress.dismiss()
    try waitForDismissal()

    let conflict = NSAlert()
    conflict.messageText = "Fake conflict"
    conflict.beginSheetModal(for: parent)
    let conflictSheet = try openSheet()
    try checkTransferSheet(!progress.present(on: parent), "Progress could present over an active conflict.")
    let secondPath = home.appendingPathComponent("second.txt").path
    let later = FileOperationProgress(completedItems: 3, totalItems: 4, currentPath: secondPath,
                                      bytesCopied: 8_192, totalBytes: 16_384, completedBytes: 14_336)
    let restoredPath = longPath + "\nPregled.txt"
    progress.update(FileOperationProgress(completedItems: 3, totalItems: 4, currentPath: restoredPath,
                                          bytesCopied: 8_192, totalBytes: 16_384, completedBytes: 14_336))
    parent.endSheet(conflictSheet)
    try waitForDismissal()
    try checkTransferSheet(queued == 1 && cancelled == 0 && progress.present(on: parent),
                           "Conflict suspension invoked an action or prevented re-presentation.")
    let resumedSheet = try openSheet()
    try checkProgressLayout(in: resumedSheet, path: restoredPath)
    progress.update(later)
    let laterBytes = ByteCountFormatter.string(fromByteCount: later.bytesCopied, countStyle: .file)
    try checkTransferSheet(resumedSheet === sheet && item.stringValue == secondPath && indicator.doubleValue == 0.875
                           && counts.stringValue.hasSuffix(" · \(laterBytes)"), "The resumed sheet lost its latest snapshot.")
    let unknown = FileOperationProgress(completedItems: 1, totalItems: 4, currentPath: secondPath, bytesCopied: 8_192)
    progress.update(unknown)
    let allowsMotion = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    try checkTransferSheet(indicator.isIndeterminate && indicator.isAnimatingProgress == allowsMotion
                           && indicator.accessibilityValueDescription()?.contains("%") == false,
                           "Unknown bytes exposed a percentage or did not respect Reduce Motion.")
    progress.update(unknown, isActive: false)
    try checkTransferSheet(indicator.isIndeterminate && !indicator.isAnimatingProgress,
                           "Inactive progress animated with an unknown total.")
    progress.update(FileOperationProgress(completedItems: 0, totalItems: 1, currentPath: secondPath, bytesCopied: 0, totalBytes: 0))
    try checkTransferSheet(!indicator.isIndeterminate && !indicator.isAnimatingProgress && indicator.doubleValue == 0
                           && indicator.accessibilityValueDescription()?.contains("%") == false,
                           "A known empty transfer was treated as a running indeterminate transfer.")
    queue.performClick(nil)
    cancel.performClick(nil)
    sendKey("\u{1b}", code: 53, in: resumedSheet)
    try checkTransferSheet(queued == 2 && cancelled == 2 && renames == 2 && refreshes == 0,
                           "Resumed progress controls did not route to their callbacks.")
    dismissOnQueue = { [weak progress] in progress?.dismiss() }
    f2(in: resumedSheet)
    try waitForDismissal()
    try checkTransferSheet(parent.makeFirstResponder(pane), "Could not focus the pane after progress was dismissed.")
    f2(in: parent, repeatKey: true)
    f2(in: parent, modifiers: .option, repeatKey: true)
    try checkTransferSheet(renames == 2 && refreshes == 0 && driveMenuRequests == 0 && queued == 3 && cancelled == 2,
                           "Holding F2 reached a pane command after progress queued the transfer.")
    releaseF2(in: parent)
    f2(in: parent)
    releaseF2(in: parent)
    try checkTransferSheet(refreshes == 1, "The next bare F2 press did not reach the rebound command (calls: \(refreshes)).")
    f2(in: parent, modifiers: .option)
    releaseF2(in: parent)
    try checkTransferSheet(driveMenuRequests == 1, "A fresh Option-F2 press did not reach the drive menu command.")
    print("SMOKE ASSERT PASS: localized transfer controls and native key routing (\(language))")
}

private func transferSheetFailure(_ message: String) -> NSError {
    NSError(domain: "TransferSheetsSmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

@MainActor
private func checkTransferSheet(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else { throw transferSheetFailure(message) }
}

@MainActor
private func waitForTransferSheet(_ description: String, until condition: () -> Bool) throws {
    let deadline = Date().addingTimeInterval(4)
    while !condition() && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    try checkTransferSheet(condition(), "Timed out waiting for \(description).")
}

@MainActor
private func transferSheetView(in view: NSView, id: String) -> NSView? {
    if view.accessibilityIdentifier() == id { return view }
    for subview in view.subviews {
        if let match = transferSheetView(in: subview, id: id) { return match }
    }
    return nil
}

@MainActor
private func visibleTransferControl<View: NSView>(_ id: String, in sheet: NSWindow) throws -> View {
    guard let content = sheet.contentView else { throw transferSheetFailure("Missing content view for \(id).") }
    content.layoutSubtreeIfNeeded()
    guard let control = transferSheetView(in: content, id: id) as? View,
          !control.isHiddenOrHasHiddenAncestor, !control.bounds.isEmpty,
          content.bounds.insetBy(dx: -1, dy: -1).contains(control.convert(control.bounds, to: content)) else {
        throw transferSheetFailure("Control \(id) is missing, hidden or clipped.")
    }
    return control
}
