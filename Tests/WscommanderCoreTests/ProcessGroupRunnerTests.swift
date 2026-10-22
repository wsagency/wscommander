import XCTest
@testable import WscommanderCore

final class ProcessGroupRunnerTests: XCTestCase {
    func testCancellationTerminatesTheProcessGroup() async throws {
        let task = Task.detached(priority: .utility) {
            try ProcessGroupRunner.run(executable: "/bin/sleep", arguments: ["30"])
        }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected process cancellation")
        } catch is CancellationError {
        }
    }

    func testCapturedOutputBoundsAndTimeout() throws {
        let output = try ProcessGroupRunner.runCaptured(
            executable: "/bin/zsh",
            arguments: ["-lc", "printf 'abcdef'; printf 'uvwxyz' >&2; exit 7"],
            outputLimit: 3,
            errorLimit: 3
        )
        XCTAssertEqual(String(decoding: output.standardOutput, as: UTF8.self), "abc")
        XCTAssertEqual(String(decoding: output.standardError, as: UTF8.self), "uvw")
        XCTAssertEqual(output.exitStatus, 7)
        XCTAssertTrue(output.outputTruncated)

        let timed = try ProcessGroupRunner.runCaptured(
            executable: "/bin/sleep",
            arguments: ["30"],
            timeout: 0.1,
            terminationGracePeriod: 0.1
        )
        XCTAssertTrue(timed.timedOut)
    }

    func testProgressResetsTheProcessDeadlineAndSilenceTimesOut() throws {
        let progressing = try ProcessGroupRunner.runCaptured(
            executable: "/bin/sh",
            arguments: ["-c", "printf a; sleep 0.2; printf b; sleep 0.2; printf c; sleep 0.2; printf d"],
            progressResetTimeout: 0.5
        )
        XCTAssertFalse(progressing.timedOut)
        XCTAssertEqual(String(decoding: progressing.standardOutput, as: UTF8.self), "abcd")

        let silent = try ProcessGroupRunner.runCaptured(
            executable: "/bin/sleep",
            arguments: ["30"],
            progressResetTimeout: 0.1,
            terminationGracePeriod: 0.1
        )
        XCTAssertTrue(silent.timedOut)
    }
}
