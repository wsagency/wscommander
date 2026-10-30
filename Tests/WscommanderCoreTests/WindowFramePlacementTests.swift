import CoreGraphics
import XCTest
@testable import WscommanderCore

final class WindowFramePlacementTests: XCTestCase {
    func testCentersAuxiliaryWindowOnVisibleParentFrame() {
        let parent = CGRect(x: 100, y: 100, width: 800, height: 600)
        let auxiliary = CGSize(width: 300, height: 200)
        let screen = CGRect(x: 0, y: 0, width: 1200, height: 900)

        let frame = WindowFramePlacement.centeredFrame(parentFrame: parent, auxiliarySize: auxiliary,
                                                       visibleFrame: screen)

        XCTAssertEqual(frame, CGRect(x: 350, y: 300, width: 300, height: 200))
    }

    func testClampsCenteredWindowToVisibleScreen() {
        let parent = CGRect(x: 1900, y: 900, width: 600, height: 400)
        let auxiliary = CGSize(width: 500, height: 400)
        let screen = CGRect(x: 1000, y: 200, width: 1200, height: 900)

        let frame = WindowFramePlacement.centeredFrame(parentFrame: parent, auxiliarySize: auxiliary,
                                                       visibleFrame: screen)

        XCTAssertEqual(frame, CGRect(x: 1700, y: 700, width: 500, height: 400))
    }
}
