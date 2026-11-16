import XCTest
@testable import WscommanderCore

final class ExternalOpenRequestTests: XCTestCase {
    func testDocumentedOpenHostFormAndStandardizesPath() throws {
        let url = try XCTUnwrap(URL(string: "wscommander://open?path=%2Ftmp%2Ffolder%2F..%2Fitem&pane=right"))
        XCTAssertEqual(ExternalOpenRequest(url: url)?.action, .open(path: "/tmp/item", pane: .right, newTab: false))
    }
    func testStandardizesEmptyDotAndParentComponents() throws {
        let cases = [
            "/tmp//a/./b/": "/tmp/a/b", "/../..": "/", "/tmp/a/../../..": "/", "/tmp/...": "/tmp/...", "/.hidden/..x": "/.hidden/..x"
        ]
        for (input, expected) in cases {
            let encoded = try XCTUnwrap(input.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
            let url = try XCTUnwrap(URL(string: "wscommander://reveal?path=\(encoded)"))
            XCTAssertEqual(ExternalOpenRequest(url: url)?.action, .reveal(path: expected), input)
        }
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

    // These vectors are also asserted against the `wsc` launcher in Tests/wsc/test-wsc.sh.
    func testCanonicalURLMatchesLauncherEncoding() {
        let cases: [(ExternalOpenRequest.Action, String)] = [
            (.open(path: "/tmp/plain", pane: .active, newTab: false), "wscommander://open?path=/tmp/plain"),
            (.open(path: "/tmp/plain", pane: .active, newTab: true), "wscommander://open?path=/tmp/plain&tab=new"),
            (.open(path: "/tmp/plain", pane: .left, newTab: false), "wscommander://open?path=/tmp/plain&pane=left"),
            (.open(path: "/tmp/plain", pane: .right, newTab: true), "wscommander://open?path=/tmp/plain&pane=right&tab=new"),
            (.open(path: "/tmp/a b/100% #1?&+=x~", pane: .active, newTab: false),
             "wscommander://open?path=/tmp/a%20b/100%25%20%231%3F%26%2B%3Dx~"),
            (.open(path: "/tmp/\u{10D}\u{107}\u{17E}\u{161}\u{111}", pane: .active, newTab: false),
             "wscommander://open?path=/tmp/%C4%8D%C4%87%C5%BE%C5%A1%C4%91"),
            (.open(path: "/tmp/c\u{30C}c\u{301}z\u{30C}s\u{30C}\u{111}", pane: .active, newTab: false),
             "wscommander://open?path=/tmp/c%CC%8Cc%CC%81z%CC%8Cs%CC%8C%C4%91"),
            (.reveal(path: "/tmp/file.txt"), "wscommander://reveal?path=/tmp/file.txt")
        ]
        for (action, expected) in cases {
            XCTAssertEqual(ExternalOpenRequest(action: action).url.absoluteString, expected)
        }
    }

    func testSpecialCharacterPathsRoundTripByteForByte() throws {
        let paths = [
            "/tmp/a b", "/tmp/100%", "/tmp/%2F", "/tmp/#hash", "/tmp/what?", "/tmp/a&b=c", "/tmp/1+1",
            "/tmp/~tilde~", "/tmp/new\nline", "/tmp/\u{10D}\u{107}\u{17E}\u{161}\u{111}\u{10C}\u{106}\u{17D}\u{160}\u{110}",
            "/tmp/c\u{30C}c\u{301}z\u{30C}s\u{30C}\u{111}", "/tmp/\u{301}leading combining mark", "/tmp/\u{1F4C1} emoji", "/"
        ]
        for path in paths {
            for action in [ExternalOpenRequest.Action.open(path: path, pane: .right, newTab: true), .reveal(path: path)] {
                let parsed = try XCTUnwrap(ExternalOpenRequest(url: ExternalOpenRequest(action: action).url), path)
                let parsedPath: String
                switch parsed.action {
                case let .open(value, pane, newTab):
                    XCTAssertEqual(pane, .right)
                    XCTAssertTrue(newTab)
                    parsedPath = value
                case let .reveal(value):
                    parsedPath = value
                }
                // String equality is canonical equivalence, so compare bytes to catch NFC/NFD changes.
                XCTAssertEqual(Array(parsedPath.utf8), Array(path.utf8), path)
            }
        }
    }

}
