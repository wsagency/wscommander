import AppKit
import WscommanderViewerUI

@MainActor
package final class ListerImageView: NSImageView {
    private var sourceSize: NSSize?
    // AppKit's NSImage representations can include the screen backing scale.
    package private(set) var decodedPixelSize: NSSize?
    var zoom: CGFloat?

    func display(_ decoded: ListerDecodedImage, in viewport: NSSize) {
        let size = NSSize(width: decoded.width, height: decoded.height)
        sourceSize = size
        decodedPixelSize = NSSize(width: decoded.pixels.width, height: decoded.pixels.height)
        let bitmap = NSImage(cgImage: decoded.pixels, size: .zero)
        bitmap.cacheMode = .never
        imageScaling = .scaleNone
        imageAlignment = .alignCenter
        image = bitmap
        layout(toFit: viewport)
    }

    func clear() {
        image = nil
        sourceSize = nil
        decodedPixelSize = nil
        zoom = nil
    }

    func fitScale(in viewport: NSSize) -> CGFloat? {
        guard let sourceSize, viewport.width > 0, viewport.height > 0 else { return nil }
        return min(viewport.width / sourceSize.width, viewport.height / sourceSize.height)
    }

    func layout(toFit viewport: NSSize) {
        guard let image, let sourceSize, let scale = zoom ?? fitScale(in: viewport) else { return }
        let displaySize = NSSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
        if image.size != displaySize {
            image.size = displaySize
            needsDisplay = true
        }
        let documentSize = NSSize(width: max(viewport.width, ceil(displaySize.width)),
                                  height: max(viewport.height, ceil(displaySize.height)))
        if frame.size != documentSize { setFrameSize(documentSize) }
    }
}

@MainActor
final class ListerContentScrollView: NSScrollView {
    override func layout() {
        super.layout()
        (documentView as? ListerImageView)?.layout(toFit: contentSize)
    }
}
