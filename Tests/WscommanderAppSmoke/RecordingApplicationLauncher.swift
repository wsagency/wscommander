import AppKit

@MainActor
final class RecordingApplicationLauncher: ExternalApplicationLaunching {
    enum Request {
        case openWithApplication(urls: [URL], appURL: URL)
        case openDefault(URL)
        case reveal([URL])
        case terminalCommand(directory: URL, command: String, script: String,
                             appURL: URL, commandURL: URL)
    }
    private(set) var requests: [Request] = []

    func open(_ urls: [URL], withApplicationAt appURL: URL, completion: @escaping (Error?) -> Void) {
        requests.append(.openWithApplication(urls: urls, appURL: appURL))
        completion(nil)
    }

    func open(_ url: URL) -> Bool {
        requests.append(.openDefault(url))
        return true
    }

    func revealInFinder(_ urls: [URL]) {
        requests.append(.reveal(urls))
    }
    func openTerminalCommand(directory: URL, command: String, completion: @escaping (Error?) -> Void) {
        let commandURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("wscommander-command-recorded.command")
        let quotedDirectory = "'" + directory.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let script = "#!/bin/zsh\ntrap 'rm -f -- \"$0\"' EXIT\ncd -- \(quotedDirectory) || exit $?\n\(command)\nstatus=$?\nexit \"$status\"\n"
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app", isDirectory: true)
        requests.append(.terminalCommand(directory: directory, command: command, script: script,
                                         appURL: terminal, commandURL: commandURL))
        completion(nil)
    }

    func terminalRequest(for command: String) -> (directory: URL, command: String, script: String,
                                                  appURL: URL, commandURL: URL)? {
        for request in requests.reversed() {
            if case let .terminalCommand(directory, recordedCommand, script, appURL, commandURL) = request,
               recordedCommand == command {
                return (directory, recordedCommand, script, appURL, commandURL)
            }
        }
        return nil
    }
}
