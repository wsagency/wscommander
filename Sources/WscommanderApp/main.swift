import Darwin
import AppKit
import WscommanderCore
if SSHAskpassChannel.runHelperIfRequested() {
    exit(EXIT_SUCCESS)
}

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let appDelegate = AppDelegate()
    application.delegate = appDelegate
    application.setActivationPolicy(.regular)
    application.run()
}
