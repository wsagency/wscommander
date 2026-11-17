import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

/// A client that does not read its replies must not be able to hold the endpoint up.
final class AutomationSocketBackpressureTests: XCTestCase {
    private var fixture: AutomationFixture!
    private var host: FakeAutomationHost!
    private var dispatcher: AutomationDispatcher!
    private var server: AutomationSocketServer!
    private var disconnected: DispatchSemaphore!
    private var client: Int32 = -1

    override func setUpWithError() throws {
        fixture = try AutomationFixture(self)
        host = FakeAutomationHost()
        // One pane.list reply with these entries is far larger than a socket buffer.
        host.entries = (0..<1500).map { FakeAutomationHost.entry(String(format: "entry-with-a-long-name-%05d.txt", $0)) }
        dispatcher = AutomationDispatcher(host: host, permissions: { AutomationPermissions() }, homeDirectory: fixture.root.path)
        disconnected = DispatchSemaphore(value: 0)
    }

    override func tearDown() {
        _ = stopWithin(5)
        dispatcher?.shutdown()
        if client >= 0 { close(client) }
    }

    private func start(_ server: AutomationSocketServer) throws {
        self.server = server
        let dispatcher = dispatcher!, disconnected = disconnected!
        try server.start(connected: { peer in AutomationSession(dispatcher: dispatcher, processID: peer.processID) },
                         disconnected: { _ in disconnected.signal() })
    }

    /// Runs `stop()` on its own thread, as the app does on the main thread, and reports whether it returned in time.
    private func stopWithin(_ seconds: TimeInterval) -> Bool {
        guard let server else { return true }
        let returned = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            server.stop()
            returned.signal()
        }
        return returned.wait(timeout: .now() + seconds) == .success
    }

    /// Connects a client that sends requests for large replies and never reads one.
    private func connectClientThatNeverReads(requests: Int) throws {
        client = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(client, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(fixture.socketURL.path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        let status = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(client, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard status == 0 else { throw AutomationSocketError.system("connect", errno) }
        for id in 0..<requests {
            var line = AutomationRequest(id: .int(Int64(id)), method: "pane.list", params: ["pane": "left", "limit": 1500]).line
            line.append(0x0a)
            let written = line.withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
            XCTAssertEqual(written, line.count)
        }
    }

    /// Waits until the endpoint has begun to send a reply, without reading any of it.
    private func waitUntilAReplyIsBeingSent() {
        var poller = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
        XCTAssertEqual(poll(&poller, 1, 60_000), 1, "the endpoint never started to reply")
        // The reply does not fit the socket buffer, so the endpoint is now in the middle of sending it.
        Thread.sleep(forTimeInterval: 0.3)
    }

    func testStopReturnsPromptlyWhileAClientIsNotReadingItsReplies() throws {
        try start(AutomationSocketServer(socketURL: fixture.socketURL))
        try connectClientThatNeverReads(requests: 3)
        waitUntilAReplyIsBeingSent()

        XCTAssertTrue(stopWithin(3), "stop() must not wait for a client that is not reading")
        XCTAssertFalse(server.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.socketURL.path))
        XCTAssertEqual(disconnected.wait(timeout: .now() + 5), .success, "the stalled connection is closed")
    }

    func testAClientThatLetsRepliesPileUpIsDisconnectedAndOthersAreStillServed() throws {
        try start(AutomationSocketServer(socketURL: fixture.socketURL, maximumPendingOutputBytes: 1_048_576))
        // Each reply is a few hundred kilobytes: the queue passes its bound after a handful.
        try connectClientThatNeverReads(requests: 12)
        XCTAssertEqual(disconnected.wait(timeout: .now() + 10), .success,
                       "replies for a client that is not reading are not buffered without limit")
        XCTAssertTrue(server.isRunning, "dropping one slow client does not stop the endpoint")
        let healthy = try AutomationSocketClient(socketURL: fixture.socketURL)
        XCTAssertEqual(try healthy.call("pane.list", ["pane": "left", "limit": 1500], timeout: 10).get()["total"], 1500,
                       "a client that reads gets a reply larger than a socket buffer")
    }
}
