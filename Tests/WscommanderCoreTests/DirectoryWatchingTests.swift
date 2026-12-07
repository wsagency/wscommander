import Foundation
import XCTest
import WscommanderCore

final class DirectoryWatchStateTests: XCTestCase {
    func testBurstCoalescesAndPreservesFullReconciliationHint() {
        var state = DirectoryWatchState()
        let token = state.startWatching(at: URL(fileURLWithPath: "/tmp/listing", isDirectory: true))

        XCTAssertTrue(state.record(DirectoryChangeBatch(eventCount: 2, requiresFullReconciliation: false), for: token))
        XCTAssertTrue(state.record(DirectoryChangeBatch(eventCount: 3, requiresFullReconciliation: true), for: token))
        XCTAssertTrue(state.record(DirectoryChangeBatch(eventCount: 1, requiresFullReconciliation: false), for: token))

        XCTAssertEqual(state.takePending(for: token), DirectoryChangeBatch(eventCount: 6, requiresFullReconciliation: true))
        XCTAssertNil(state.takePending(for: token))
    }

    func testRestartedWatchRejectsStaleEventsAndDoesNotStopNewToken() {
        var state = DirectoryWatchState()
        let oldToken = state.startWatching(at: URL(fileURLWithPath: "/tmp/old", isDirectory: true))
        XCTAssertTrue(state.record(DirectoryChangeBatch(eventCount: 1, requiresFullReconciliation: false), for: oldToken))
        let newToken = state.startWatching(at: URL(fileURLWithPath: "/tmp/new", isDirectory: true))

        XCTAssertFalse(state.record(DirectoryChangeBatch(eventCount: 10, requiresFullReconciliation: true), for: oldToken))
        XCTAssertNil(state.takePending(for: oldToken))
        XCTAssertFalse(state.stopWatching(oldToken))
        XCTAssertTrue(state.isCurrent(newToken))
        XCTAssertTrue(state.record(DirectoryChangeBatch(eventCount: 2, requiresFullReconciliation: false), for: newToken))
        XCTAssertEqual(state.takePending(for: newToken), DirectoryChangeBatch(eventCount: 2, requiresFullReconciliation: false))
        XCTAssertTrue(state.stopWatching(newToken))
        XCTAssertFalse(state.isCurrent(newToken))
    }

    func testDirectChildOrSelfFilterIgnoresDeepSubdirectories() {
        let watchedRoots: Set<String> = ["/Users/test", "/private/var/test"]
        XCTAssertTrue(FSEventsDirectoryWatcher.isDirectChildOrSelf("/Users/test", ofWatchedRoots: watchedRoots))
        XCTAssertTrue(FSEventsDirectoryWatcher.isDirectChildOrSelf("/Users/test/", ofWatchedRoots: watchedRoots))
        XCTAssertTrue(FSEventsDirectoryWatcher.isDirectChildOrSelf("/Users/test/Desktop", ofWatchedRoots: watchedRoots))
        XCTAssertTrue(FSEventsDirectoryWatcher.isDirectChildOrSelf("/private/var/test/file.txt/", ofWatchedRoots: watchedRoots))

        XCTAssertFalse(FSEventsDirectoryWatcher.isDirectChildOrSelf("/Users/test/Library/Caches/foo", ofWatchedRoots: watchedRoots))
        XCTAssertFalse(FSEventsDirectoryWatcher.isDirectChildOrSelf("/Users/test/Desktop/nested/file.txt", ofWatchedRoots: watchedRoots))
        XCTAssertFalse(FSEventsDirectoryWatcher.isDirectChildOrSelf("/Users/other/Desktop", ofWatchedRoots: watchedRoots))
        XCTAssertFalse(FSEventsDirectoryWatcher.isDirectChildOrSelf("/", ofWatchedRoots: watchedRoots))
    }
}

final class FSEventsDirectoryWatchingTests: XCTestCase {
    func testWatcherReportsBoundedRealFilesystemEvent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Wscommander-FSEvents-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try FSEventsDirectoryWatcher(latency: 0.05).watch(root)
        defer { session.stop() }
        try Data("event fixture".utf8).write(to: root.appendingPathComponent("created.txt"))
        let event = await withTaskGroup(of: DirectoryChangeBatch?.self) { group in
            group.addTask {
                var iterator = session.events.makeAsyncIterator()
                return await iterator.next()
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }

        XCTAssertNotNil(event, "FSEvents should report a local fixture change within four seconds.")
        XCTAssertGreaterThan(event?.eventCount ?? 0, 0)
    }

    func testWatcherIgnoresDeepSubdirectoryNoise() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Wscommander-FSEvents-Deep-\(UUID().uuidString)", isDirectory: true)
        let deepSubdir = root.appendingPathComponent("deep/sub", isDirectory: true)
        try FileManager.default.createDirectory(at: deepSubdir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try? await Task.sleep(nanoseconds: 500_000_000)

        let session = try FSEventsDirectoryWatcher(latency: 0.05).watch(root)
        defer { session.stop() }
        try? await Task.sleep(nanoseconds: 150_000_000)

        var iterator = session.events.makeAsyncIterator()
        try Data("noise".utf8).write(to: deepSubdir.appendingPathComponent("noise.txt"))

        let noiseEvent = await withTaskGroup(of: DirectoryChangeBatch?.self) { group in
            group.addTask { await iterator.next() }
            group.addTask {
                try? await Task.sleep(nanoseconds: 500_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        XCTAssertNil(noiseEvent, "Deep subdirectory writes should not emit a watched-root change batch.")

        let directSession = try FSEventsDirectoryWatcher(latency: 0.05).watch(root)
        defer { directSession.stop() }
        try? await Task.sleep(nanoseconds: 100_000_000)
        try Data("direct".utf8).write(to: root.appendingPathComponent("direct.txt"))
        let directEvent = await withTaskGroup(of: DirectoryChangeBatch?.self) { group in
            group.addTask {
                var directIter = directSession.events.makeAsyncIterator()
                return await directIter.next()
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        XCTAssertNotNil(directEvent, "Direct child creation must still emit a change batch.")
        XCTAssertGreaterThan(directEvent?.eventCount ?? 0, 0)
    }
}
