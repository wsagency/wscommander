import Foundation
import XCTest
@testable import WscommanderCore

final class CommandLineInterpreterTests: XCTestCase {
    func testParsesCDPathsAndExistingItems() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true)
        let current = root.appendingPathComponent("current", isDirectory: true)
        let spaced = current.appendingPathComponent("folder with spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: spaced, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        let file = current.appendingPathComponent("item.txt")
        try Data("item".utf8).write(to: file)

        XCTAssertEqual(CommandLineInterpreter.parse("cd", currentDirectory: current, homeDirectory: home), .changeDirectory(home))
        guard case .changeDirectory(let parent) = CommandLineInterpreter.parse(
            "cd ..",
            currentDirectory: current,
            homeDirectory: home
        ) else {
            return XCTFail("cd .. should resolve to the parent directory.")
        }
        XCTAssertEqual(parent.path, root.path)
        XCTAssertEqual(CommandLineInterpreter.parse("cd ~/", currentDirectory: current, homeDirectory: home), .changeDirectory(home))
        XCTAssertEqual(CommandLineInterpreter.parse("cd 'folder with spaces'", currentDirectory: current, homeDirectory: home), .changeDirectory(spaced))
        XCTAssertEqual(CommandLineInterpreter.parse("item.txt", currentDirectory: current, homeDirectory: home), .openItem(file))
        XCTAssertEqual(CommandLineInterpreter.parse("'folder with spaces'", currentDirectory: current, homeDirectory: home), .openItem(spaced))
        XCTAssertEqual(
            CommandLineInterpreter.parse("echo hello", currentDirectory: current, homeDirectory: home),
            .runShell(command: "echo hello", workingDirectory: current)
        )
    }

    func testShellExecutionCapturesStreamsExitStatusAndTruncation() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let result = try await CommandLineInterpreter.execute(
            command: "printf stdout; printf stderr >&2; exit 7",
            workingDirectory: directory
        )

        XCTAssertEqual(result.standardOutput, "stdout")
        XCTAssertEqual(result.standardError, "stderr")
        XCTAssertEqual(result.exitStatus, 7)
        XCTAssertFalse(result.outputTruncated)
        XCTAssertFalse(result.timedOut)

        let truncated = try await CommandLineInterpreter.execute(
            command: "printf 1234567890",
            workingDirectory: directory,
            outputLimit: 4
        )
        XCTAssertEqual(truncated.standardOutput, "1234")
        XCTAssertTrue(truncated.outputTruncated)
    }

    func testProgramStreamsBoundedOutputWithoutShellExpansion() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let argument = "-Ž file'\n$(touch injected)"
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        let result = try await CommandLineInterpreter.executeProgram(
            executable: "/usr/bin/printf", arguments: ["%s", argument], workingDirectory: directory,
            outputLimit: argument.utf8.count - 1, onStandardOutput: { chunk in continuation.yield(chunk) }
        )
        continuation.finish()
        var streamed = Data()
        for await chunk in stream { streamed.append(chunk) }
        XCTAssertEqual(streamed, Data(argument.utf8.dropLast()))
        XCTAssertEqual(result.standardOutput, String(argument.dropLast()))
        XCTAssertTrue(result.outputTruncated)
        XCTAssertEqual(result.exitStatus, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("injected").path))
    }

    func testShellStdinIsNullAndBackgroundProcessesStopOnTimeoutOrCancellation() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let catStarted = Date()
        let cat = try await CommandLineInterpreter.execute(command: "cat", workingDirectory: directory)
        XCTAssertEqual(cat.standardOutput, "")
        XCTAssertEqual(cat.exitStatus, 0)
        XCTAssertLessThan(Date().timeIntervalSince(catStarted), 2)

        let timeoutStarted = Date()
        let timedOut = try await CommandLineInterpreter.execute(
            command: "(sleep 30 &); sleep 30",
            workingDirectory: directory,
            timeout: 0.2,
            terminationGracePeriod: 0.2
        )
        XCTAssertTrue(timedOut.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(timeoutStarted), 2)

        let cancellationStarted = Date()
        let task = Task {
            try await CommandLineInterpreter.execute(
                command: "sleep 30 & sleep 30",
                workingDirectory: directory,
                terminationGracePeriod: 0.2
            )
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Shell execution should observe cancellation.")
        } catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(cancellationStarted), 2)
    }

    func testHistoryDeduplicatesAndKeepsNewestFiftyCommands() {
        var history = CommandLineHistory()
        history.add("first")
        history.add("second")
        history.add("first")
        XCTAssertEqual(history.commands, ["first", "second"])

        for index in 0..<60 { history.add("command-\(index)") }
        XCTAssertEqual(history.commands.count, CommandLineHistory.maximumCount)
        XCTAssertEqual(history.commands.first, "command-59")
        XCTAssertFalse(history.commands.contains("first"))
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
