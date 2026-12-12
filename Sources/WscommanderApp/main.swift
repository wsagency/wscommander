import Darwin
import AppKit
import WscommanderCore
if SSHAskpassChannel.runHelperIfRequested() {
    exit(EXIT_SUCCESS)
}

// Do not instantiate NSApplication, start a workspace, or open any windows for launchd.
if CommandLine.arguments.dropFirst().first == "--wsc-sync" {
    let arguments = Array(CommandLine.arguments.dropFirst(2))
    Task.detached { exit(await SyncServices.command(arguments)) }
    dispatchMain()
}

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let appDelegate = AppDelegate()
    application.delegate = appDelegate
    application.setActivationPolicy(.regular)
    application.run()
}
