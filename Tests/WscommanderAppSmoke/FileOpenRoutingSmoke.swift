import AppKit
import WscommanderCore
import WscommanderEditor
import WscommanderLister

@MainActor
enum FileOpenRoutingSmoke {
    static func run(app: AppDelegate, root: URL, archive: URL, remote: RemoteConnectionProfile) throws {
        let left = app.leftPane!
        let right = app.rightPane!
        let mainWindow = app.window!
        let dispatcher = app.commandDispatcher!
        let recording = app.applicationLauncher as! RecordingApplicationLauncher
        let editorID = "com.apple.TextEdit"
        let missingID = "org.example.wscommander-smoke-missing-editor"
        let rejected = NSError(domain: "FileOpenRoutingSmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: "fixture rejection"])
        let directory = root.appendingPathComponent("file-open-routing", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try verifyAppDiscovery(in: directory)
        let text = directory.appendingPathComponent("ordinary.TXT")
        let binary = directory.appendingPathComponent("sample.BIN")
        let pdf = directory.appendingPathComponent("document.PDF")
        let brokenImage = directory.appendingPathComponent("broken.png")
        let html = directory.appendingPathComponent("sample.html")
        try Data("ordinary text\n".utf8).write(to: text)
        try Data([0, 1, 2, 0xff]).write(to: binary)
        try Data("%PDF-1.4\n".utf8).write(to: pdf)
        try Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x81]).write(to: brokenImage)
        let htmlSource = "<!doctype html><title>Routing fixture</title><p>Read-only source</p>"
        try Data(htmlSource.utf8).write(to: html)

        func update(_ change: (inout ViewerEditorTerminalSettings) -> Void) throws {
            var settings = app.settingsCoordinator.settings
            change(&settings.viewerEditorTerminal)
            _ = try app.settingsCoordinator.replace(with: settings, changedKeys: [.viewerEditorTerminal])
        }
        func navigate(_ pane: PaneViewController, _ location: PaneLocation) throws {
            ViewChangeTurn.user { pane.goToLocation(location) }
            try wait("loading \(location)") { pane.navigation.location == location && !pane.isListingInProgress }
        }
        func select(_ name: String, in pane: PaneViewController? = nil, origin: PaneViewChangeOrigin = .user) throws {
            let pane = pane ?? left
            pane.onActivate?()
            let missing: [String]
            if origin == .automation { missing = ViewChangeTurn.automation { pane.selectEntries(named: [name]) } }
            else { missing = ViewChangeTurn.user { pane.selectEntries(named: [name]) } }
            try check(missing.isEmpty && pane.selectedEntries.map(\.name) == [name], "Could not select \(name).")
        }
        func launches(since index: Int, for url: URL) -> [String] {
            recording.requests.dropFirst(index).compactMap { request in
                if case let .openWithApplication(urls, appURL) = request, urls.map(\.path) == [url.path] {
                    return Bundle(url: appURL)?.bundleIdentifier
                }
                return nil
            }
        }
        func expectLister(_ name: String, mode: Int? = nil) throws {
            try wait("Lister showing \(name)") {
                guard let window = app.fileInspectorWindowController?.window, window.isVisible,
                      window.title.hasSuffix(name) else { return false }
                guard let mode, let content = window.contentView else { return true }
                let segment: NSSegmentedControl? = find("inspector-mode", in: content)
                return segment?.selectedSegment == mode
            }
        }
        func closeLister() { app.fileInspectorWindowController?.window?.close() }
        func pressFileKey(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) throws {
            guard let table = app.activePane.focusView as? CommanderTableView,
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                               windowNumber: mainWindow.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode) else {
                throw failure("Could not send a function key to the pane.")
            }
            mainWindow.makeKeyAndOrderFront(nil)
            table.keyDown(with: event)
        }

        // A newly constructed inspector must honor patterns before its first render,
        // including a file staged asynchronously from an archive.
        let stagedArchive = directory.appendingPathComponent("source.zip")
        _ = try ZipArchiveWriter.create(from: [html], at: stagedArchive)
        try update { $0 = ViewerEditorTerminalSettings(viewAsTextPatterns: "*.html") }
        try navigate(left, .archive(archiveURL: stagedArchive, innerPath: ""))
        try select(html.lastPathComponent)
        try check(app.fileInspectorWindowController == nil, "The staged HTML fixture must be the first inspector request.")
        try check(dispatcher.invoke("file.inspect"), "F3 was unavailable for staged HTML.")
        var sawWeb = false
        try wait("first staged HTML as source without Web") {
            guard let content = app.fileInspectorWindowController?.window?.contentView else { return false }
            let web: NSView? = find("inspector-web-view", in: content)
            let mode: NSSegmentedControl? = find("inspector-mode", in: content)
            sawWeb = sawWeb || web != nil || mode?.selectedSegment == 4
            let source: NSTextView? = find("inspector-text-view", in: content)
            return mode?.selectedSegment == 0 && source?.string == htmlSource
        }
        try check(!sawWeb, "Staged HTML entered Web before applying the text pattern.")
        closeLister()
        print("SMOKE ASSERT PASS: the first staged HTML request uses the text pattern before rendering")

        try update { $0 = ViewerEditorTerminalSettings() }
        try navigate(left, .local(directory))
        try select(text.lastPathComponent)
        let initialLaunches = recording.requests.count
        try check(dispatcher.invoke("file.inspect"), "F3 was unavailable for a regular local file.")
        try expectLister(text.lastPathComponent, mode: 0)
        closeLister()
        try check(dispatcher.invoke("file.edit"), "F4 was unavailable for a regular local file.")
        try wait("built-in editor") { app.textEditors.controller(for: text) != nil }
        app.textEditors.controller(for: text)?.window?.close()
        try check(recording.requests.count == initialLaunches, "Default F3 or F4 attempted an external launch.")

        try configureFromSettings(app: app, editorID: editorID, missingID: missingID)
        let saved = try SettingsStore(url: app.settingsCoordinator.settingsURL).loadOrBackup().settings.viewerEditorTerminal
        try check(saved.configuredViewerApplication?.bundleIdentifier == editorID && saved.editorBundleIdentifier == missingID,
                  "Settings did not persist the installed viewer and custom editor bundle ID.")
        try check(saved.externalViewerFallback == FileApplicationCatalog.systemPreview && saved.viewerReadOnlyFallback == .hex,
                  "Settings did not persist the Preview and Hex fallbacks.")
        guard case .application(let override) = saved.editor(for: binary), override.bundleIdentifier == editorID else {
            throw failure("Settings did not persist the mixed-case editor override.")
        }

        try check(saved.prefersText(for: html), "Settings did not persist the text patterns.")
        let forceStart = recording.requests.count
        for (url, viewID, editID) in [(html, "file.inspect", "file.edit"), (text, "file.openAsText", "file.forceEditAsText")] {
            try select(url.lastPathComponent)
            try check(dispatcher.invoke(CommandID(viewID)), "Text view command was unavailable.")
            try expectLister(url.lastPathComponent, mode: 0)
            try wait("source text instead of an external viewer") {
                guard let content = app.fileInspectorWindowController?.window?.contentView,
                      let source: NSTextView = find("inspector-text-view", in: content) else { return false }
                return source.string.contains(url == html ? htmlSource : "ordinary text")
            }
            closeLister()
            try check(dispatcher.invoke(CommandID(editID)), "Text edit command was unavailable.")
            try wait("built-in editor for the requested source") { app.textEditors.controller(for: url) != nil }
            app.textEditors.controller(for: url)?.window?.close()
        }
        try select(pdf.lastPathComponent)
        for id: CommandID in ["file.openAsText", "file.forceEditAsText"] {
            try check(dispatcher.invoke(id), "Forced command unavailable on PDF.")
            try expectLister(pdf.lastPathComponent, mode: 1)
            try check(app.textEditors.controller(for: pdf) == nil, "A binary PDF reached the editor.")
            closeLister()
        }
        try check(recording.requests.count == forceStart, "A text request launched an external app.")
        try update { $0.viewAsTextPatterns = "" }
        print("SMOKE ASSERT PASS: text patterns and explicit opens bypass external apps and preserve binary guards")

        try select(binary.lastPathComponent)
        let binaryStart = recording.requests.count
        try pressFileKey("\u{F706}", keyCode: 99)
        try expectLister(binary.lastPathComponent, mode: 1)
        try check(recording.requests.count == binaryStart, "A built-in extension override handed off the file.")
        closeLister()
        try pressFileKey("\u{F707}", keyCode: 118)
        try check(launches(since: binaryStart, for: binary) == [editorID], "F4 rejected a configured non-text file.")

        let created = directory.appendingPathComponent("new sample.bIN")
        let createStart = recording.requests.count
        try pressFileKey("\u{F707}", keyCode: 118, modifiers: .shift)
        guard let sheet = mainWindow.attachedSheet, let content = sheet.contentView,
              let name = first(in: content, matching: { (field: NSTextField) in field.isEditable }),
              let button = first(in: content, matching: { (button: NSButton) in button.title == "Continue" }) else {
            throw failure("Shift+F4 did not open its name sheet.")
        }
        name.stringValue = created.lastPathComponent
        button.performClick(nil)
        try wait("Shift+F4 creating and handing off the new file") {
            FileManager.default.fileExists(atPath: created.path) && launches(since: createStart, for: created) == [editorID]
        }
        try wait("pane refresh after creation") { !left.isListingInProgress }

        recording.completeOpenWithApplication = { _, appURL, complete in
            complete(Bundle(url: appURL)?.bundleIdentifier == editorID ? rejected : nil)
        }
        try select(pdf.lastPathComponent)
        let pdfStart = recording.requests.count
        _ = dispatcher.invoke("file.inspect")
        try wait("Preview fallback for PDF") {
            launches(since: pdfStart, for: pdf) == [editorID, FileOpenApplication.previewBundleIdentifier]
        }

        recording.completeOpenWithApplication = { _, _, complete in complete(rejected) }
        let rejectedPreviewStart = recording.requests.count
        _ = dispatcher.invoke("file.inspect")
        try expectLister(pdf.lastPathComponent, mode: 1)
        try check(launches(since: rejectedPreviewStart, for: pdf) == [editorID, FileOpenApplication.previewBundleIdentifier],
                  "A rejected Preview fallback did not end in read-only Hex.")
        closeLister()

        try select(text.lastPathComponent)
        let textStart = recording.requests.count
        _ = dispatcher.invoke("file.inspect")
        try expectLister(text.lastPathComponent, mode: 1)
        try check(launches(since: textStart, for: text) == [editorID], "Preview was tried for an unsupported text file.")
        closeLister()
        let missingStart = recording.requests.count
        try update { $0.editorReadOnlyFallback = .text }
        _ = dispatcher.invoke("file.edit")
        try expectLister(text.lastPathComponent, mode: 0)
        try check(recording.requests.count == missingStart, "An unavailable editor caused an implicit launch.")
        closeLister()

        try select(binary.lastPathComponent)
        try update { $0.editorReadOnlyFallback = .hex }
        let rejectedEditorStart = recording.requests.count
        _ = dispatcher.invoke("file.edit")
        try expectLister(binary.lastPathComponent, mode: 1)
        try check(launches(since: rejectedEditorStart, for: binary) == [editorID], "Rejected editor did not fall back to the Lister.")
        closeLister()

        // The first launch fails after a later F3 in the other pane has presented a file.
        var finishEarlier: ((Error?) -> Void)?
        recording.completeOpenWithApplication = { _, _, complete in finishEarlier = complete }
        try select(pdf.lastPathComponent)
        _ = dispatcher.invoke("file.inspect")
        try check(finishEarlier != nil, "Could not defer the external viewer completion.")
        let staleStart = recording.requests.count
        try navigate(right, .local(directory))
        try select(binary.lastPathComponent, in: right)
        _ = dispatcher.invoke("file.inspect")
        try expectLister(binary.lastPathComponent, mode: 1)
        finishEarlier?(rejected)
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        try check(recording.requests.count == staleStart && app.fileInspectorWindowController?.window?.title.hasSuffix(binary.lastPathComponent) == true,
                  "A stale launch failure replaced the current Lister request or launched a fallback.")
        closeLister()
        recording.completeOpenWithApplication = nil

        try update {
            let missingCopy = directory.appendingPathComponent("Missing TextEdit.app")
            $0.defaultViewer = .application(.init(bundleIdentifier: editorID, bundlePath: missingCopy.path))
            $0.externalViewerFallback = .init(bundleIdentifier: editorID)
        }
        try select(text.lastPathComponent)
        let distinctAppStart = recording.requests.count
        _ = dispatcher.invoke("file.inspect")
        try check(launches(since: distinctAppStart, for: text) == [editorID],
                  "An unavailable app path suppressed a working copy with the same bundle ID.")

        try update {
            $0.defaultViewer = .builtIn
            $0.externalViewerFallback = FileApplicationCatalog.systemPreview
            $0.viewerReadOnlyFallback = .text
        }
        try select(brokenImage.lastPathComponent)
        var finishPreview: ((Error?) -> Void)?
        recording.completeOpenWithApplication = { _, _, complete in finishPreview = complete }
        let failedImageStart = recording.requests.count
        _ = dispatcher.invoke("file.inspect")
        try wait("automatic Lister failure handing the PNG to Preview") {
            finishPreview != nil && app.fileInspectorWindowController?.window?.isVisible == false
        }
        try check(launches(since: failedImageStart, for: brokenImage) == [FileOpenApplication.previewBundleIdentifier],
                  "The Lister did not use the configured Preview fallback after image decoding failed.")
        finishPreview?(rejected)
        try expectLister(brokenImage.lastPathComponent, mode: 1)
        closeLister()

        finishPreview = nil
        _ = dispatcher.invoke("file.inspect")
        try wait("an outstanding native Preview handoff") { finishPreview != nil }
        try select(text.lastPathComponent)
        _ = dispatcher.invoke("file.inspect")
        try expectLister(text.lastPathComponent, mode: 0)
        finishPreview?(rejected)
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        try check(app.fileInspectorWindowController?.window?.title.hasSuffix(text.lastPathComponent) == true,
                  "A stale native Preview handoff replaced a newer Lister request.")
        closeLister()
        recording.completeOpenWithApplication = nil

        try update {
            $0.defaultEditor = .builtIn
            $0.editorReadOnlyFallback = .hex
            $0.setOverride(.init(viewer: .builtIn, editor: .builtIn), forExtension: "bin")
        }
        try select(binary.lastPathComponent)
        let builtInEditorStart = recording.requests.count
        _ = dispatcher.invoke("file.edit")
        try expectLister(binary.lastPathComponent, mode: 1)
        try check(mainWindow.attachedSheet == nil && recording.requests.count == builtInEditorStart,
                  "An unsupported built-in editor read departed from the configured Hex fallback.")
        closeLister()
        print("SMOKE ASSERT PASS: native failures use the configured viewer and editor fallbacks")

        try select(text.lastPathComponent)
        _ = dispatcher.invoke("file.edit")
        try select(binary.lastPathComponent)
        _ = dispatcher.invoke("file.inspect")
        try wait("a superseded successful editor read") { !app.textEditors.isOpening }
        try check(app.textEditors.controller(for: text) == nil, "A superseded F4 displayed its editor window.")
        closeLister()
        try update { $0.editorReadOnlyFallback = nil }
        _ = dispatcher.invoke("file.edit")
        try select(text.lastPathComponent)
        _ = dispatcher.invoke("file.inspect")
        try wait("a superseded unsupported editor read") { !app.textEditors.isOpening }
        try check(mainWindow.attachedSheet == nil, "A superseded F4 displayed a failure sheet.")
        closeLister()

        _ = dispatcher.invoke("file.edit")
        try wait("an editor with an existing buffer") { app.textEditors.controller(for: text) != nil }
        guard let existingEditor = app.textEditors.controller(for: text) else { throw failure("Missing existing editor.") }
        existingEditor.textView.insertText("unsaved ", replacementRange: .init(location: 0, length: 0))
        try check(existingEditor.hasUnsavedChanges, "The existing editor fixture was not dirty.")
        try update { $0.defaultEditor = .application(.init(bundleIdentifier: editorID)) }
        let dirtyEditorStart = recording.requests.count
        _ = dispatcher.invoke("file.edit")
        try check(recording.requests.count == dirtyEditorStart && existingEditor.hasUnsavedChanges
                    && existingEditor.window?.firstResponder === existingEditor.textView,
                  "F4 did not focus the existing dirty editor after choosing a new default app.")
        existingEditor.close()
        print("SMOKE ASSERT PASS: F4 discards superseded reads and focuses an existing editor")

        try update {
            $0.defaultViewer = .application(.init(bundleIdentifier: editorID))
            $0.defaultEditor = $0.defaultViewer
        }
        try select(html.lastPathComponent, origin: .automation)
        left.userRequestedPreview()
        let automationStart = recording.requests.count
        _ = dispatcher.invoke("file.inspect")
        try expectLister(html.lastPathComponent, mode: 0)
        guard let lister = app.fileInspectorWindowController else { throw failure("Missing inert Lister.") }
        lister.reloadInspectorFile()
        try wait("a user-reloaded automation-selected HTML file as source") {
            guard let content = lister.window?.contentView,
                  let textView: NSTextView = find("inspector-text-view", in: content) else { return false }
            return lister.showsAutomationChosenFile && textView.string == htmlSource
        }
        closeLister()
        try select(text.lastPathComponent, origin: .automation)
        left.setViewMode(.brief)
        defer { left.setViewMode(.full) }
        try check(left.previewProvenance.selectionIsFromAutomation, "A view-mode change reassigned an automation selection to the user.")
        _ = dispatcher.invoke("file.inspect")
        try expectLister(text.lastPathComponent, mode: 0)
        closeLister()
        _ = dispatcher.invoke("file.edit")
        try wait("built-in editor for automation-selected file") { app.textEditors.controller(for: text) != nil }
        app.textEditors.controller(for: text)?.window?.close()
        try check(recording.requests.count == automationStart, "F3 or F4 sent an automation-selected file to another app.")
        left.setViewMode(.full)

        func expectStagedFile(_ location: PaneLocation, name: String) throws {
            try navigate(left, location)
            try select(name)
            let before = recording.requests.count
            for command: CommandID in ["file.openAsText", "file.forceEditAsText"] {
                try check(!dispatcher.isAvailable(command) && !dispatcher.invoke(command),
                          "A local-only text command ran on a staged file.")
            }
            if case .archive = location { try check(!dispatcher.isAvailable("file.edit"), "Editing was available in an archive.") }
            _ = dispatcher.invoke("file.inspect")
            try expectLister(name, mode: 0)
            try check(recording.requests.count == before, "A staged file was sent to an external viewer.")
            closeLister()
        }
        let archiveName = "archive-payload.txt"
        try expectStagedFile(.archive(archiveURL: archive, innerPath: "archive-source"), name: archiveName)
        let remoteName = "routing-remote.txt"
        let remoteFile = URL(fileURLWithPath: remote.initialPath).appendingPathComponent(remoteName)
        try Data("remote payload\n".utf8).write(to: remoteFile)
        var connection: Result<Void, Error>?
        Task { @MainActor in
            do { try await left.router.remote.connect(profileID: remote.id); connection = .success(()) }
            catch { connection = .failure(error) }
        }
        try wait("fixture SFTP connection") { connection != nil }
        try connection?.get()
        try expectStagedFile(.remote(profileID: remote.id, path: remote.initialPath), name: remoteName)
        let before = recording.requests.count
        try check(dispatcher.invoke("file.edit"), "F4 unavailable for connected remote file.")
        try wait("remote editor") { app.textEditors.controllers.contains { $0.fileURL.lastPathComponent == remoteName } }
        guard let editor = app.textEditors.controllers.first(where: { $0.fileURL.lastPathComponent == remoteName }),
              let window = editor.window else { throw failure("Missing remote editor.") }
        let staging = editor.fileURL.deletingLastPathComponent()
        try check(editor.fileURL != remoteFile && editor.textView.string == "remote payload\n", "Wrong remote working copy.")
        _ = dispatcher.invoke("file.edit")
        try check(app.textEditors.controllers.filter { $0.fileURL.lastPathComponent == remoteName }.count == 1,
                  "F4 duplicated a remote session.")
        func removeSave(_ controller: TextEditorWindowController) throws {
            let presenter = app.operationPresenter
            let previous = Set(presenter.automationOperations.map(\.id))
            try check(NSApp.sendAction(NSSelectorFromString("pauseQueue:"), to: presenter, from: nil), "Could not pause queue.")
            defer { _ = NSApp.sendAction(NSSelectorFromString("resumeQueue:"), to: presenter, from: nil) }
            controller.textView.string = "removed save"
            controller.saveDocument(nil)
            try wait("paused edit upload") {
                presenter.automationOperations.contains { !previous.contains($0.id) && $0.state == .queued }
            }
            guard let row = presenter.automationOperations.first(where: { !previous.contains($0.id) }) else {
                throw failure("Missing queued save.")
            }
            let remove = NSButton()
            remove.identifier = NSUserInterfaceItemIdentifier(row.id.uuidString)
            try check(NSApp.sendAction(NSSelectorFromString("removeQueuedOperation:"), to: presenter, from: remove),
                      "Could not remove queued save.")
            try wait("removed save cancellation") { controller.window?.attachedSheet != nil }
            guard let body = controller.window?.attachedSheet?.contentView,
                  let cancel = first(in: body, matching: { (button: NSButton) in button.title == "Cancel" }) else {
                throw failure("Missing cancellation sheet.")
            }
            cancel.performClick(nil)
            try wait("dismiss removed save") { controller.window?.attachedSheet == nil }
        }
        try removeSave(editor)
        try check((try? Data(contentsOf: remoteFile)) == Data("remote payload\n".utf8), "Removed save was published.")
        editor.textView.string = "first save"
        editor.saveDocument(nil)
        editor.textView.string = "second save"
        editor.saveDocument(nil)
        try wait("queued remote saves") {
            (try? Data(contentsOf: remoteFile)) == Data("second save".utf8) && window.subtitle.contains("Upload unconfirmed")
        }
        try check(app.operationPresenter.automationOperations.contains { $0.state == .failed("Upload unconfirmed") },
                  "The Operations list reported a readback-only upload as completed.")
        try Data("other edits".utf8).write(to: remoteFile)
        editor.textView.string = "conflicting save"
        editor.saveDocument(nil)
        try wait("remote conflict sheet") { window.attachedSheet != nil }
        guard let sheet = window.attachedSheet, let content = sheet.contentView,
              let cancel = first(in: content, matching: { (button: NSButton) in button.title == "Cancel" }),
              first(in: content, matching: { (button: NSButton) in button.title == "Save Copy…" }) != nil else {
            throw failure("Missing remote conflict actions.")
        }
        cancel.performClick(nil)
        try wait("cancelled remote conflict") { window.attachedSheet == nil }
        let unchanged = try Data(contentsOf: remoteFile)
        try check(unchanged == Data("other edits".utf8), "Cancelling replaced remote edits.")
        editor.saveDocument(nil)
        try wait("retry remote conflict") { window.attachedSheet != nil }
        guard let content = window.attachedSheet?.contentView,
              let overwrite = first(in: content, matching: { (button: NSButton) in button.title == "Overwrite Remote" }) else {
            throw failure("Missing remote overwrite action.")
        }
        overwrite.performClick(nil)
        try wait("explicit remote overwrite") {
            (try? Data(contentsOf: remoteFile)) == Data("conflicting save".utf8) && window.subtitle.contains("Upload unconfirmed")
        }
        try check(!window.subtitle.contains("Uploaded") && window.subtitle.contains("Remote backup at"), "Missing backup path for a server without digests.")
        editor.close()
        try wait("remote staging cleanup") { !FileManager.default.fileExists(atPath: staging.path) }
        try wait("remote backup and local recovery notice") { mainWindow.attachedSheet != nil }
        guard let notice = mainWindow.attachedSheet?.contentView,
              first(in: notice, matching: { (field: NSTextField) in field.stringValue == "Upload unconfirmed" }) != nil,
              let info = first(in: notice, matching: { (field: NSTextField) in field.stringValue.contains("Backups kept on the server") }),
              let localLine = info.stringValue.components(separatedBy: "\n").first,
              localLine.hasPrefix("Your local copy is at "), localLine.hasSuffix(".") else {
            throw failure("Missing local and remote recovery paths.")
        }
        let localPath = String(localLine.dropFirst("Your local copy is at ".count).dropLast())
        try check((try? Data(contentsOf: URL(fileURLWithPath: localPath))) == Data("conflicting save".utf8),
                  "The readback-only server lost the editor recovery bytes.")
        try check(info.stringValue.contains("/.ws-"), "Missing retained remote backup names.")
        try dismissRecovery("OK")
        // A missing recovery directory and a substituted working file leave only the
        // in-memory save. Closing must keep it and a confirmed quit must still be vetoed.
        let recovery = directory.appendingPathComponent("unavailable")
        let coordinator = RemoteEditCoordinator(app: app, recoveryRoot: recovery)
        try wait("refreshed remote listing") { !left.isListingInProgress }
        try select(remoteName)
        guard let item = left.selectedEntries.first else { throw failure("Missing recovery fixture.") }
        coordinator.open(item, in: left) { true }
        try wait("recovery editor") { app.textEditors.controllers.contains { $0.fileURL.lastPathComponent == remoteName } }
        guard let pending = app.textEditors.controllers.first(where: { $0.fileURL.lastPathComponent == remoteName }) else {
            throw failure("Missing recovery editor.")
        }
        try removeSave(pending)
        let working = pending.fileURL
        try Data("unowned file".utf8).write(to: working, options: .atomic)
        pending.close()
        try wait("failed recovery") { mainWindow.attachedSheet != nil }
        func dismissRecovery(_ title: String) throws {
            guard let body = mainWindow.attachedSheet?.contentView,
                  let button = first(in: body, matching: { (button: NSButton) in button.title == title }) else {
                throw failure("Missing recovery action \(title).")
            }
            button.performClick(nil)
            try wait("dismiss recovery sheet") { mainWindow.attachedSheet == nil }
        }
        try dismissRecovery("Cancel")
        let quit = Timer(timeInterval: 0.1, repeats: false) { _ in
            MainActor.assumeIsolated { NSApp.stopModal(withCode: .alertSecondButtonReturn) }
        }
        RunLoop.main.add(quit, forMode: .modalPanel)
        try check(!coordinator.prepareToQuit(), "Allowed quit without a verified copy.")
        try wait("quit recovery veto") { mainWindow.attachedSheet != nil }
        try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: false)
        guard let body = mainWindow.attachedSheet?.contentView,
              let retry = first(in: body, matching: { (button: NSButton) in button.title == "Retry" }) else {
            throw failure("Pending save could not be retried.")
        }
        retry.performClick(nil)
        try wait("recovery retained after quit veto") {
            guard let folder = try? FileManager.default.contentsOfDirectory(at: recovery, includingPropertiesForKeys: nil).first
            else { return false }
            return (try? Data(contentsOf: folder.appendingPathComponent(remoteName))) == Data("removed save".utf8)
        }
        try wait("verified recovery notice") { mainWindow.attachedSheet != nil }
        try dismissRecovery("OK")
        try check((try? Data(contentsOf: working)) == Data("unowned file".utf8), "Removed another file during recovery.")
        try FileManager.default.removeItem(at: working.deletingLastPathComponent())
        try check(recording.requests.count == before, "Remote F4 launched another application.")
    }

    private static func verifyAppDiscovery(in directory: URL) throws {
        let manager = FileManager.default
        let domains = ["System Apps", "Local Apps", "User Apps"].map { directory.appendingPathComponent($0, isDirectory: true) }
        func fixtureApp(named name: String, in folder: URL) throws -> FileOpenApplication {
            let app = folder.appendingPathComponent("\(name).app", isDirectory: true)
            let contents = app.appendingPathComponent("Contents", isDirectory: true)
            let binaries = contents.appendingPathComponent("MacOS", isDirectory: true)
            try manager.createDirectory(at: binaries, withIntermediateDirectories: true)
            let identifier = "org.example.wscommander.routing-smoke.\(name)"
            let info = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "fixture", "CFBundlePackageType": "APPL"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
            try manager.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: binaries.appendingPathComponent("fixture"))
            return .init(bundleIdentifier: identifier, bundlePath: app.path)
        }
        let system = try fixtureApp(named: "System", in: domains[0])
        let local = try fixtureApp(named: "Local", in: domains[1].appendingPathComponent("Utilities", isDirectory: true))
        let user = try fixtureApp(named: "User", in: domains[2])
        let manual = try fixtureApp(named: "Manual", in: directory.appendingPathComponent("Other Folder", isDirectory: true))
        let found = FileApplicationCatalog.installedApplications(in: domains)
        try check(found == [system, local, user], "App discovery missed a search domain or included an app outside its folders.")
        try check(FileApplicationCatalog.url(for: manual)?.path == manual.bundlePath, "The explicit .app path could not be resolved.")
    }

    private static func configureFromSettings(app: AppDelegate, editorID: String, missingID: String) throws {
        app.showSettings()
        guard let settingsWindow = NSApp.windows.first(where: { $0.title == "Settings" }), let content = settingsWindow.contentView,
              let tabs: NSTabView = find("settings-tabs", in: content) else { throw failure("Settings UI was unavailable.") }
        defer { settingsWindow.close() }
        tabs.selectTabViewItem(withIdentifier: "viewer-editor-terminal")
        guard let viewer: FileApplicationPicker = find("settings-viewer-default", in: content),
              let editor: FileApplicationPicker = find("settings-editor-default", in: content),
              let fallback: FileApplicationPicker = find("settings-viewer-fallback-app", in: content),
              let patterns: NSTextField = find("settings-viewer-viewAsTextPatterns", in: content),
              let viewerMode: NSPopUpButton = find("settings-viewer-fallback-mode", in: content),
              let editorMode: NSPopUpButton = find("settings-editor-fallback-mode", in: content),
              let add: NSButton = find("settings-extension-add", in: content),
              let list: NSTableView = find("settings-extension-overrides", in: content) else { throw failure("Settings routing controls were unavailable.") }
        patterns.stringValue = "*.htm?; tfstate"
        if let action = patterns.action { _ = NSApp.sendAction(action, to: patterns.target, from: patterns) }
        try check(choose(in: viewer) { ($0.representedObject as? FileOpenApplication)?.bundleIdentifier == editorID },
                  "The installed-app picker did not list TextEdit.")
        try check(choose(in: fallback) { ($0.representedObject as? FileOpenApplication) == FileApplicationCatalog.systemPreview },
                  "Apple Preview was missing from the fallback picker.")
        for popup in [viewerMode, editorMode] {
            popup.selectItem(at: 2)
            if let action = popup.action { _ = NSApp.sendAction(action, to: popup.target, from: popup) }
        }
        try withModal({ choose(in: editor) { $0.title == "Enter Bundle ID…" } }) { body in
            guard let field: NSTextField = find("settings-application-bundle-id", in: body) else { return false }
            field.stringValue = missingID
            return true
        }
        try withModal({ add.performClick(nil); return true }) { body in
            guard let field: NSTextField = find("settings-extension-name", in: body),
                  let extensionViewer: FileApplicationPicker = find("settings-extension-viewer", in: body),
                  let extensionEditor: FileApplicationPicker = find("settings-extension-editor", in: body) else { return false }
            field.stringValue = " .BIN "
            return choose(in: extensionViewer) { $0.action != nil && $0.title == "Internal Lister" }
                && choose(in: extensionEditor) { ($0.representedObject as? FileOpenApplication)?.bundleIdentifier == editorID }
        }
        try check(list.numberOfRows == 1 && list.selectedRow == 0, "The saved extension override did not appear in Settings.")
    }

    private static func choose(in picker: FileApplicationPicker, matching: (NSMenuItem) -> Bool) -> Bool {
        guard let menu = picker.menu else { return false }
        picker.menuNeedsUpdate(menu)
        guard let item = menu.items.first(where: { !$0.isSeparatorItem && $0.action != nil && matching($0) }),
              let action = item.action else { return false }
        return NSApp.sendAction(action, to: item.target, from: item)
    }

    private static func withModal(_ open: () -> Bool, fill: @escaping (NSView) -> Bool) throws {
        var didFill = false
        let deadline = Date().addingTimeInterval(8)
        let timer = Timer(timeInterval: 0.03, repeats: true) { timer in
            MainActor.assumeIsolated {
                if let body = NSApp.modalWindow?.contentView, fill(body) {
                    didFill = true
                    timer.invalidate()
                    NSApp.stopModal(withCode: .alertFirstButtonReturn)
                } else if Date() >= deadline {
                    timer.invalidate()
                    if NSApp.modalWindow != nil { NSApp.abortModal() }
                }
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        try check(open() && didFill, "Could not drive a Settings routing dialog.")
    }

    private static func find<T: NSView>(_ id: String, in root: NSView) -> T? {
        first(in: root) { (view: T) in view.accessibilityIdentifier() == id }
    }

    private static func first<T: NSView>(in root: NSView, matching: (T) -> Bool) -> T? {
        if let candidate = root as? T, matching(candidate) { return candidate }
        for view in root.subviews {
            if let match = first(in: view, matching: matching) { return match }
        }
        return nil
    }

    private static func wait(_ name: String, condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(8)
        while !condition() {
            guard Date() < deadline else { throw failure("Timed out waiting for \(name).") }
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03))
        }
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw failure(message) }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "WscommanderAppSmoke.FileOpenRouting", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
