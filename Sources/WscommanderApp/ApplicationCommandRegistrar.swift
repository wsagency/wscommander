import AppKit
import WscommanderCore

@MainActor
extension AppDelegate {
    func registerApplicationCommandFamily() {
        let dispatcher = commandDispatcher!
        dispatcher.register("application.about") { _ in NSApplication.shared.orderFrontStandardAboutPanel(nil) }
        dispatcher.register("application.quit") { _ in NSApplication.shared.terminate(nil) }
        dispatcher.register("settings.open") { [weak self] _ in self?.showSettings() }
        dispatcher.register("commandPalette.show") { [weak self] _ in self?.showCommandPalette() }
        dispatcher.register("commandPalette.execute") { [weak self] _ in self?.commandPaletteWindowController?.runSelectedCommand() }
        dispatcher.register("commandPalette.cancel") { [weak self] _ in self?.commandPaletteWindowController?.closePalette() }
    }
}
