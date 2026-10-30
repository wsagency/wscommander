import CoreGraphics
import Foundation

public enum WindowFramePlacement {
    public static func centeredFrame(parentFrame: CGRect, auxiliarySize: CGSize,
                                     visibleFrame: CGRect) -> CGRect {
        let visibleParentFrame = parentFrame.intersection(visibleFrame)
        let anchorFrame = visibleParentFrame.isNull || visibleParentFrame.isEmpty
            ? visibleFrame
            : visibleParentFrame
        let maxX = max(visibleFrame.minX, visibleFrame.maxX - auxiliarySize.width)
        let maxY = max(visibleFrame.minY, visibleFrame.maxY - auxiliarySize.height)
        let origin = CGPoint(x: anchorFrame.midX - auxiliarySize.width / 2,
                             y: anchorFrame.midY - auxiliarySize.height / 2)
        return CGRect(x: min(max(origin.x, visibleFrame.minX), maxX),
                      y: min(max(origin.y, visibleFrame.minY), maxY),
                      width: auxiliarySize.width, height: auxiliarySize.height)
    }
}
