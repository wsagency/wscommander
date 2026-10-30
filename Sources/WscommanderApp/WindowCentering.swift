import AppKit
import WscommanderCore

@MainActor
enum WindowCentering {
    static func center(_ auxiliaryWindow: NSWindow?, on parentWindow: NSWindow?) {
        guard let auxiliaryWindow,
              let parentWindow = auxiliaryWindow.sheetParent ?? parentWindow else { return }
        let visibleFrame = parentWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? parentWindow.frame
        let frame = WindowFramePlacement.centeredFrame(parentFrame: parentWindow.frame,
                                                       auxiliarySize: auxiliaryWindow.frame.size,
                                                       visibleFrame: visibleFrame)
        auxiliaryWindow.setFrameOrigin(frame.origin)
    }
}
