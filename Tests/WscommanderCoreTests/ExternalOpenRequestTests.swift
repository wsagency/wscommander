import XCTest
@testable import WscommanderCore

final class ExternalOpenRequestTests: XCTestCase {
    func testDocumentedOpenHostFormAndStandardizesPath() throws {
        let url = try XCTUnwrap(URL(string: "wscommander://open?path=%2Ftmp%2Ffolder%2F..%2Fitem&pane=right"))
        XCTAssertEqual(ExternalOpenRequest(url: url)?.action, .open(path: "/tmp/item", pane: .right, newTab: false))
    }
    func testOpenDefaultsToActivePane() throws {
        let url = try XCTUnwrap(URL(string: "wscommander://open?path=%2Ftmp%2Ffolder"))
        XCTAssertEqual(ExternalOpenRequest(url: url)?.action, .open(path: "/tmp/folder", pane: .active, newTab: false))
    }

    func testOpenCanRequestNewTabWithPane() throws {
        let url = try XCTUnwrap(URL(string: "wscommander://open?path=%2Ftmp%2Ffolder&pane=left&tab=new"))
        XCTAssertEqual(ExternalOpenRequest(url: url)?.action, .open(path: "/tmp/folder", pane: .left, newTab: true))
    }

    func testRejectsMalformedRequests() {
        let malformed = [
            "wscommander://unknown?path=%2Ftmp",
            "wscommander://open?path=relative",
            "wscommander://open?path=%2Ftmp&path=%2Fother",
            "wscommander://open?path=%2Ftmp&pane=left&pane=right",
            "wscommander://open?path=%2Ftmp&extra=x",
            "wscommander://open?path=%2Ftmp&pane=",
            "wscommander://open?path",
            "wscommander://open?path=%2Ftmp&pane=sideways",
            "wscommander://open?path=%2Ftmp&tab=existing",
            "wscommander://reveal?path=%2Ftmp&tab=existing",
            "wscommander://open?path=%2Ftmp&tab=new&tab=new",
            "wscommander://user@open?path=%2Ftmp",
            "wscommander://user:password@open?path=%2Ftmp",
            "wscommander://open:42?path=%2Ftmp",
            "wscommander://open/run?path=%2Ftmp",
            "wscommander://open/?path=%2Ftmp",
            "wscommander://reveal/?path=%2Ftmp"
        ]
        for value in malformed {
            XCTAssertNil(ExternalOpenRequest(url: URL(string: value)!), value)
        }
    }

    func testRevealRequestIgnoresNewTab() throws {
        let url = try XCTUnwrap(URL(string: "wscommander://reveal?path=%2Ftmp%2Fitem&tab=new"))
        XCTAssertEqual(ExternalOpenRequest(url: url)?.action, .reveal(path: "/tmp/item"))
    }

}
