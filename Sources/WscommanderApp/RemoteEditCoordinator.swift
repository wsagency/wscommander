import AppKit
import WscommanderCore

/// Only a successful write by the built-in editor can start a remote save. In particular,
/// changes made by another app to the working file are never uploaded by a watcher.
@MainActor
final class RemoteEditCoordinator {
    private final class Edit {
        let session: RemoteEditSession
        weak var editor: TextEditorWindowController?
        var baseline: RemoteEditSession.Version
        var latest: Data?
        var uploading = false
        var savedAs = false

        init(_ session: RemoteEditSession, _ editor: TextEditorWindowController) {
            self.session = session
            self.editor = editor
            baseline = session.version
        }
    }

    private unowned let app: AppDelegate
    private var edits: [Edit] = []
    private var openings: [UUID: Task<Void, Never>] = [:]
    private var quitting = false

    init(app: AppDelegate) { self.app = app }

    func open(_ item: PaneEntry, in pane: PaneViewController, isCurrent: @escaping () -> Bool) {
        if let edit = edits.first(where: { $0.session.matches(item) }) {
            if let editor = edit.editor { editor.present() }
            else { pane.setStatus(String(localized: "Uploading remote changes…")) }
            return
        }
        let location = pane.navigation.location
        let provider = pane.router.remote
        let id = UUID()
        pane.setStatus(String(localized: "Downloading for editing…"))
        openings[id] = Task { [self] in
            defer { openings[id] = nil }
            do {
                let session = try await RemoteEditSession.open(item, in: location, provider: provider)
                var presented = false
                defer { if !presented { cleanup(session) } }
                guard isCurrent() else { return }
                let loaded = try await Task.detached(priority: .userInitiated) {
                    try session.validateWorkingCopy()
                    return try TextDocumentFile.load(from: session.fileURL)
                }.value
                guard isCurrent(), !Task.isCancelled else { return }
                let editor = app.textEditors.present(loaded, parent: app.window, remote: true)
                let edit = Edit(session, editor)
                presented = true
                edits.append(edit)
                let closed = editor.onClose
                editor.onClose = { [weak self, weak edit] in
                    closed?()
                    guard let self, let edit else { return }
                    edit.editor = nil
                    self.finishIfClosed(edit)
                }
                editor.remoteSession = session
                editor.onRemoteSave = { [weak self, weak edit] url, data, snapshot in
                    guard let self, let edit else { return }
                    self.saved(edit, url: url, data: data, snapshot: snapshot)
                }
                editor.window?.subtitle = String(localized: "Remote file · Saves upload automatically")
                pane.setStatus(editor.window?.subtitle ?? "")
            } catch {
                if isCurrent() { pane.setStatus(error.localizedDescription) }
            }
        }
    }

    private func saved(_ edit: Edit, url: URL, data: Data, snapshot: TextFileSnapshot) {
        guard url == edit.session.fileURL else {
            // Save As continues as a local document. Never redirect later saves to the server.
            edit.savedAs = edit.latest == nil || edit.latest == data
            edit.editor?.remoteSession = nil
            edit.editor?.onRemoteSave = nil
            edit.editor?.window?.subtitle = ""
            edit.editor = nil
            finishIfClosed(edit)
            return
        }
        edit.latest = data
        do {
            try edit.session.recordSave(snapshot)
            if !edit.uploading { enqueue(edit, expected: edit.baseline) }
        } catch {
            failed(edit, message: error.localizedDescription)
        }
    }

    private func enqueue(_ edit: Edit, expected: RemoteEditSession.Version) {
        guard !quitting, let data = edit.latest else { return }
        edit.uploading = true
        edit.editor?.window?.subtitle = String(localized: "Uploading remote changes…")
        let upload = RemoteEditUpload(session: edit.session, expected: expected, bytes: data)
        let operation = upload.operation
        app.operationPresenter.run(operation, in: app.window) { [weak self] report in
            guard let self, !self.quitting else { return }
            edit.uploading = false
            switch upload.result {
            case .uploaded(let version):
                edit.baseline = version
                if edit.latest == data { edit.latest = nil }
                if edit.latest != nil, !edit.savedAs {
                    self.enqueue(edit, expected: version)
                    return
                }
                edit.editor?.window?.subtitle = String(localized: "Remote file · Uploaded")
                for pane in [self.app.leftPane, self.app.rightPane].compactMap({ $0 })
                    where pane.navigation.location == operation.destination && !pane.hasPendingLocationChange {
                    pane.refresh(origin: .ambient)
                }
                self.finishIfClosed(edit)
            case .conflict(let current):
                self.failed(edit, message: String(localized: "The remote file changed. Overwrite that version or save a local copy."), conflict: current)
            case nil:
                if case .failed(let reason) = report.items.first?.outcome {
                    self.failed(edit, message: reason)
                } else {
                    self.failed(edit, message: String(localized: "Operation cancelled."))
                }
            }
        }
    }

    private func failed(_ edit: Edit, message: String, conflict: RemoteEditSession.Version? = nil) {
        guard let window = edit.editor?.window else { finishIfClosed(edit); return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Remote changes not uploaded")
        window.subtitle = alert.messageText
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Save Copy…"))
        if conflict != nil {
            alert.addButton(withTitle: String(localized: "Overwrite Remote")).hasDestructiveAction = true
        }
        alert.beginSheetModal(for: window) { [weak self, weak edit] response in
            guard let self, let edit, let editor = edit.editor, !self.quitting else { return }
            if response == .alertSecondButtonReturn { editor.saveDocumentAs(nil) }
            if response == .alertThirdButtonReturn, let conflict { self.enqueue(edit, expected: conflict) }
        }
    }

    private func cleanup(_ session: RemoteEditSession) {
        if let kept = session.cleanup() { app.activePane.setStatus(kept) }
    }

    private func finishIfClosed(_ edit: Edit) {
        guard edit.editor == nil, !edit.uploading, !quitting else { return }
        edits.removeAll { $0 === edit }
        if !edit.savedAs, let data = edit.latest {
            let path = recover(edit, data: data)
            let alert = NSAlert()
            alert.messageText = String(localized: "Remote changes not uploaded")
            alert.informativeText = String(localized: "Your local copy is at \(path).")
            alert.beginSheetModal(for: app.window)
        } else {
            cleanup(edit.session)
        }
    }

    private func recover(_ edit: Edit, data: Data) -> String {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Wscommander", isDirectory: true)
        do {
            let url = try edit.session.recover(data, in: root)
            cleanup(edit.session)
            return url.path
        } catch {
            // Keep the original working file if the recovery volume is full.
            return edit.session.fileURL.path
        }
    }

    func prepareToQuit() -> Bool {
        if edits.contains(where: { $0.latest != nil && !$0.savedAs }) {
            let alert = NSAlert()
            alert.messageText = String(localized: "Remote changes not uploaded")
            alert.informativeText = String(localized: "Quitting stops pending uploads. Keep local copies in Application Support?")
            alert.addButton(withTitle: String(localized: "Cancel"))
            alert.addButton(withTitle: String(localized: "Keep Copies and Quit"))
            guard alert.runModal() == .alertSecondButtonReturn else { return false }
        }
        quitting = true
        for task in openings.values { task.cancel() }
        return true
    }

    func finishTermination() async {
        for task in openings.values { await task.value }
        var paths: [String] = []
        for edit in edits {
            if let data = edit.latest, !edit.savedAs { paths.append(recover(edit, data: data)) }
            else { cleanup(edit.session) }
        }
        edits.removeAll()
        if !paths.isEmpty {
            let alert = NSAlert()
            alert.messageText = String(localized: "Local copies kept")
            alert.informativeText = paths.joined(separator: "\n")
            alert.runModal()
        }
    }
}
