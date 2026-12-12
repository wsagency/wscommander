import AppKit
import WscommanderCore
import WscommanderEditor

/// Only a successful write by the built-in editor can start a remote save. In particular,
/// changes made by another app to the working file are never uploaded by a watcher.
@MainActor
final class RemoteEditCoordinator {
    private final class Edit {
        let session: RemoteEditSession
        weak var editor: TextEditorWindowController?
        var baseline: RemoteEditSession.Version
        var latest: Data?
        // Without a server digest, readback can verify only the handle we opened.
        // Keep one recoverable local version even after a successful readback.
        var readBackCopy: Data?
        var recoveryData: Data? { latest ?? readBackCopy }
        var remoteBackups: [String] = []
        var pathsToCheck: [String] = []
        var uploading = false
        var savedAs = false
        var quitCopy: URL?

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

    private let recoveryRoot: URL

    init(app: AppDelegate, recoveryRoot: URL? = nil) {
        self.app = app
        self.recoveryRoot = recoveryRoot ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Wscommander", isDirectory: true)
    }

    func open(_ item: PaneEntry, in pane: PaneViewController, isCurrent: @escaping () -> Bool) {
        if let edit = edits.first(where: { $0.session.matches(item) }) {
            if let editor = edit.editor { editor.present() }
            else if edit.uploading { pane.setStatus(String(localized: "Uploading remote changes…")) }
            else { finishIfClosed(edit) }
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
                editor.window?.subtitle = session.requiresLocalSave
                    ? String(localized: "This connection supports local saves only. Save a copy on your Mac.")
                    : String(localized: "Remote file · Saves upload automatically")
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
        app.operationPresenter.run(operation, in: app.window, notifyOnRemoval: true) { [weak self] report in
            guard let self else { return }
            if let path = upload.retainedBackup { edit.remoteBackups.append(path) }
            if let path = upload.backupToCheck { edit.pathsToCheck.append(path) }
            guard !self.quitting else { return }
            edit.uploading = false
            switch upload.result {
            case .uploaded(let version), .unconfirmed(let version):
                // A provisional baseline still goes through the full conflict check on the next save.
                edit.baseline = version
                edit.readBackCopy = upload.needsLocalRecovery ? data : nil
                if edit.latest == data { edit.latest = nil }
                if edit.latest != nil, !edit.savedAs {
                    self.enqueue(edit, expected: version)
                    return
                }
                if upload.needsLocalRecovery {
                    if let path = upload.retainedBackup {
                        edit.editor?.window?.subtitle = String(localized: "Upload unconfirmed · Remote backup at \(path)")
                    } else {
                        edit.editor?.window?.subtitle = String(localized: "Upload unconfirmed")
                    }
                } else {
                    edit.editor?.window?.subtitle = String(localized: "Remote file · Uploaded")
                }
                for pane in [self.app.leftPane, self.app.rightPane].compactMap({ $0 })
                    where pane.navigation.location == operation.destination && !pane.hasPendingLocationChange {
                    pane.refresh(origin: .ambient)
                }
                self.finishIfClosed(edit)
            case .conflict(let current):
                self.failed(edit, message: String(localized: "The remote file changed. Overwrite that version or save a local copy."), conflict: current)
            case nil:
                if case .failed(let reason) = report.items.first?.outcome {
                    let hasBackup = upload.backupToCheck != nil || upload.retainedBackup != nil
                    let advice = hasBackup && edit.editor != nil ? "\n\n" + self.recoveryAdvice : ""
                    self.failed(edit, message: reason + advice)
                } else {
                    self.failed(edit, message: String(localized: "Operation cancelled."))
                }
            }
        }
    }

    private func failed(_ edit: Edit, message: String, conflict: RemoteEditSession.Version? = nil) {
        guard let window = edit.editor?.window else { finishIfClosed(edit, failure: message); return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Remote save needs attention")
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

    private var recoveryAdvice: String {
        String(localized: "Refresh the remote folder and show hidden files. Compare the original, backup and local copy. Restore a verified backup only if the original name is free.")
    }

    private func backupNotice(_ edit: Edit) -> String {
        var sections: [String] = []
        if !edit.remoteBackups.isEmpty {
            sections.append(String(localized: "Backups kept on the server") + "\n" + edit.remoteBackups.joined(separator: "\n"))
        }
        if !edit.pathsToCheck.isEmpty {
            sections.append(String(localized: "Check these remote paths") + "\n" + edit.pathsToCheck.joined(separator: "\n"))
        }
        guard !sections.isEmpty else { return "" }
        return "\n\n" + (sections + [recoveryAdvice]).joined(separator: "\n\n")
    }

    private func finishIfClosed(_ edit: Edit, failure: String? = nil) {
        guard edit.editor == nil, !edit.uploading, !quitting else { return }
        if !edit.savedAs, let data = edit.recoveryData {
            do {
                let copy = try edit.session.recoverOrKeepWorkingCopy(data, in: recoveryRoot)
                if copy != edit.session.fileURL { cleanup(edit.session) }
                let path = copy.path
                let alert = NSAlert()
                alert.messageText = edit.latest == nil ? String(localized: "Upload unconfirmed") : String(localized: "Remote save needs attention")
                alert.informativeText = String(localized: "Your local copy is at \(path).") + backupNotice(edit)
                if let failure { alert.informativeText += "\n\n" + failure }
                alert.beginSheetModal(for: app.window)
            } catch {
                // Keep both the session and its exact saved bytes for retry, including on quit.
                recoveryFailed(edit)
                return
            }
        } else {
            cleanup(edit.session)
            let notice = backupNotice(edit)
            if !notice.isEmpty {
                let alert = NSAlert()
                alert.messageText = String(localized: "Remote save needs attention")
                alert.informativeText = notice.trimmingCharacters(in: .newlines)
                alert.beginSheetModal(for: app.window)
            }
        }
        edits.removeAll { $0 === edit }
    }

    private func recoveryFailed(_ edit: Edit, kept: [String] = []) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = String(localized: "Remote save needs attention")
        alert.informativeText = String(localized: "Could not verify a local copy. Your edits are still in memory. Free disk space and try again before quitting.")
        alert.addButton(withTitle: String(localized: "Cancel"))
        if !kept.isEmpty {
            alert.informativeText += "\n\n" + String(localized: "Local copies kept") + "\n" + kept.joined(separator: "\n")
        }
        if edit.editor == nil { alert.addButton(withTitle: String(localized: "Retry")) }
        alert.beginSheetModal(for: app.window) { [weak self, weak edit] response in
            if response == .alertSecondButtonReturn, let edit { self?.finishIfClosed(edit) }
        }
    }

    func prepareToQuit() -> Bool {
        if edits.contains(where: { $0.latest != nil && !$0.savedAs }) {
            let alert = NSAlert()
            alert.messageText = String(localized: "Remote save needs attention")
            alert.informativeText = String(localized: "Quitting stops pending uploads. Keep local copies in Application Support?")
            alert.addButton(withTitle: String(localized: "Cancel"))
            alert.addButton(withTitle: String(localized: "Keep Copies and Quit"))
            guard alert.runModal() == .alertSecondButtonReturn else { return false }
        }
        // Do this while shutdown can still be cancelled and all editors remain usable.
        var copies: [(Edit, URL)] = []
        for edit in edits where !edit.savedAs {
            guard let data = edit.recoveryData else { continue }
            do { copies.append((edit, try edit.session.recoverOrKeepWorkingCopy(data, in: recoveryRoot))) }
            catch {
                recoveryFailed(edit, kept: copies.compactMap { other, url in
                    url == other.session.fileURL ? nil : url.path
                })
                return false
            }
        }
        for (edit, copy) in copies { edit.quitCopy = copy }
        quitting = true
        for task in openings.values { task.cancel() }
        return true
    }

    func finishTermination() async {
        for task in openings.values { await task.value }
        var paths: [String] = []
        for edit in edits {
            if let copy = edit.quitCopy {
                let status = edit.readBackCopy == nil ? "" : String(localized: "Upload unconfirmed") + "\n"
                paths.append(status + copy.path + backupNotice(edit))
            } else if !edit.remoteBackups.isEmpty || !edit.pathsToCheck.isEmpty {
                paths.append(backupNotice(edit))
            }
            if edit.quitCopy != edit.session.fileURL { cleanup(edit.session) }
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
