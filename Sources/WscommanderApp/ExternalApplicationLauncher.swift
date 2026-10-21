import AppKit

@MainActor
public protocol ExternalApplicationLaunching {
    func open(_ urls: [URL], withApplicationAt appURL: URL, completion: @escaping (Error?) -> Void)
    func open(_ url: URL) -> Bool
    func revealInFinder(_ urls: [URL])
    func openTerminalCommand(directory: URL, command: String, completion: @escaping (Error?) -> Void)
}

@MainActor
final class WorkspaceApplicationLauncher: ExternalApplicationLaunching {
    func open(_ urls: [URL], withApplicationAt appURL: URL, completion: @escaping (Error?) -> Void) {
        NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, error in completion(error) }
    }

    func open(_ url: URL) -> Bool { NSWorkspace.shared.open(url) }

    func openTerminalCommand(directory: URL, command: String, completion: @escaping (Error?) -> Void) {
        let commandFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("wscommander-command-\(UUID().uuidString).command")
        let quotedDirectory = "'" + directory.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let script = "#!/bin/zsh\ntrap 'rm -f -- \"$0\"' EXIT\ncd -- \(quotedDirectory) || exit $?\n\(command)\nstatus=$?\nexit \"$status\"\n"
        do {
            try Data(script.utf8).write(to: commandFile, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: commandFile.path)
            let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app", isDirectory: true)
            open([commandFile], withApplicationAt: terminal) { error in
                if error != nil { try? FileManager.default.removeItem(at: commandFile) }
                completion(error)
            }
        } catch {
            try? FileManager.default.removeItem(at: commandFile)
            completion(error)
        }
    }
    func revealInFinder(_ urls: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(urls) }
}
