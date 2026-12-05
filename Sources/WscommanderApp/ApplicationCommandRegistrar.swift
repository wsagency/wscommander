import AppKit
import WscommanderCore

@MainActor
extension AppDelegate {
    func registerApplicationCommandFamily() {
        let dispatcher = commandDispatcher!
        dispatcher.register("application.about") { _ in
            let description = String(localized: "A native macOS dual-pane file manager for local folders, archives, FTP, and SFTP.")
            let credits = "\(description)\n\nCreated by Kristijan Lukacin (@klukacin)"
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            NSApplication.shared.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(string: credits, attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .paragraphStyle: paragraph,
                .foregroundColor: NSColor.labelColor,
            ])])
        }
        dispatcher.register("application.onboarding") { [weak self] _ in self?.showOnboarding(force: true) }
        dispatcher.register("application.checkForUpdates") { [weak self] _ in self?.checkForUpdates(userInitiated: true) }
        dispatcher.register("application.quit") { _ in NSApplication.shared.terminate(nil) }
        dispatcher.register("settings.open") { [weak self] _ in self?.showSettings() }
        dispatcher.register("commandPalette.show") { [weak self] _ in self?.showCommandPalette() }
        dispatcher.register("commandPalette.execute") { [weak self] _ in self?.commandPaletteWindowController?.runSelectedCommand() }
        dispatcher.register("commandPalette.cancel") { [weak self] _ in self?.commandPaletteWindowController?.closePalette() }
    }
}
