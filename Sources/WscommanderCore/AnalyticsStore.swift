import Foundation

public enum AnalyticsRetention: Int, Codable, CaseIterable, Sendable {
    case month = 30, quarter = 90, year = 365, forever = 0
}

public enum AnalyticsRange: Int, CaseIterable, Sendable {
    case today = 1, week = 7, month = 30, all = 0
}

public enum AnalyticsOperation: String, CaseIterable, Sendable {
    case copy, move, trash, delete, pack, extract, sync
}

public enum AnalyticsRoute: String, CaseIterable, Sendable {
    case clone, stream, local, external, smbRead, smbWrite, smbBoth, direct, sftpRead, sftpWrite, ftpRead, ftpWrite
}

public enum AnalyticsClient: String, Codable, Sendable {
    case claudeCode, claudeDesktop, codex, other

    init(_ name: String) {
        switch name.lowercased() {
        case "claude-code", "claude code", "claude-cli": self = .claudeCode
        case "claude desktop", "claude-desktop", "claude-ai": self = .claudeDesktop
        case "codex", "codex-cli", "codex-mcp-client", "codex_desktop": self = .codex
        default: self = .other
        }
    }
}

public enum AnalyticsCounter: String, CaseIterable, Sendable {
    case launches, activeDays, jobs, cancellations, errors, overwrite, skip, rename, checksums
    case calls, read, view, mutating, trash, delete, commandBlocks, protectedBlocks, permissionBlocks
    case toolErrors, timeouts, searched, inspected, agentCopyBytes, agentMoveBytes, agentArchiveBytes, agentTrashItems
    case text, hex, image, markdown
}

public struct AnalyticsCall: Codable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        case success, commandBlocked, protectedLocation, denied, timeout, error
    }
    public let time: Date
    public let session: UUID
    public let client: AnalyticsClient
    public let tool: String
    public let outcome: Outcome
    public let milliseconds: Double
}

/// Mergeable daily samples. Keep three significant digits for quantiles, exact sums and peaks.
/// A busy client polling thousands of times adds counts to bins instead of retaining a call log.
public struct AnalyticsDistribution: Codable, Sendable {
    public private(set) var count = 0
    public private(set) var sum = 0.0
    public private(set) var peak = 0.0
    private var bins: [Int: Int] = [:]
    public var average: Double { count == 0 ? 0 : sum / Double(count) }

    // Keep mergeable bins on disk. A user export reports the same statistics as the dashboard.
    fileprivate static let export = CodingUserInfoKey(rawValue: "analytics.export")!
    private enum Fields: String, CodingKey { case count, sum, peak, bins, average, p50, p95 }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Fields.self)
        try fields.encode(count, forKey: .count)
        try fields.encode(sum, forKey: .sum)
        try fields.encode(peak, forKey: .peak)
        if encoder.userInfo[Self.export] as? Bool == true {
            try fields.encode(average, forKey: .average)
            try fields.encode(percentile(0.5), forKey: .p50)
            try fields.encode(percentile(0.95), forKey: .p95)
        } else {
            try fields.encode(bins, forKey: .bins)
        }
    }

    mutating func add(_ value: Double) {
        guard value.isFinite, value >= 0 else { return }
        count += 1
        sum += value
        peak = max(peak, value)
        let scale = max(-9, Int(floor(log10(max(1e-9, value)))) - 2)
        let key = (scale + 10) * 1001 + Int((value / pow(10, Double(scale))).rounded())
        bins[key, default: 0] += 1
    }

    mutating func merge(_ other: Self) {
        count += other.count
        sum += other.sum
        peak = max(peak, other.peak)
        bins.merge(other.bins, uniquingKeysWith: +)
    }

    public func percentile(_ fraction: Double) -> Double {
        guard count > 0, fraction.isFinite else { return 0 }
        let rank = max(1, Int(ceil(Double(count) * min(1, max(0, fraction)))))
        if fraction == 0.5, count.isMultiple(of: 2) {
            return (value(at: rank) + value(at: rank + 1)) / 2
        }
        return value(at: rank)
    }

    private func value(at position: Int) -> Double {
        var rank = position
        for key in bins.keys.sorted() {
            rank -= bins[key]!
            if rank <= 0 { return Double(key % 1001) * pow(10, Double(key / 1001 - 10)) }
        }
        return peak
    }
}

public struct AnalyticsVolume: Codable, Sendable {
    public fileprivate(set) var items = 0
    public fileprivate(set) var bytes: Int64 = 0
    public fileprivate(set) var speed = AnalyticsDistribution()

    mutating func merge(_ other: Self) {
        items += other.items
        bytes = FileOperationProgress.addingBytes(bytes, other.bytes)
        speed.merge(other.speed)
    }
}

public struct AnalyticsReport: Codable, Sendable {
    public fileprivate(set) var activeSeconds = 0.0
    public fileprivate(set) var uptimeSeconds = 0.0
    public fileprivate(set) var counters: [String: Int] = [:]
    public fileprivate(set) var commands: [String: Int] = [:]
    public fileprivate(set) var clients: [String: Int] = [:]
    public fileprivate(set) var tools: [String: Int] = [:]
    public fileprivate(set) var operations: [String: AnalyticsVolume] = [:]
    public fileprivate(set) var routes: [String: AnalyticsVolume] = [:]
    public fileprivate(set) var endpoints: [String: AnalyticsVolume] = [:]
    public fileprivate(set) var throughput = AnalyticsDistribution()
    public fileprivate(set) var waitSeconds = AnalyticsDistribution()
    public fileprivate(set) var latencyMS = AnalyticsDistribution()
    public fileprivate(set) var recent: [AnalyticsCall] = []

    public subscript(_ key: AnalyticsCounter) -> Int { counters[key.rawValue, default: 0] }

    fileprivate mutating func count(_ key: AnalyticsCounter, _ value: Int = 1) {
        let next = self[key].addingReportingOverflow(value)
        counters[key.rawValue] = next.overflow ? .max : next.partialValue
    }

    fileprivate mutating func merge(_ other: Self) {
        uptimeSeconds += other.uptimeSeconds
        activeSeconds += other.activeSeconds
        if other.activeSeconds > 0 { count(.activeDays) }
        counters.merge(other.counters) { previous, increment in
            let next = previous.addingReportingOverflow(increment)
            return next.overflow ? .max : next.partialValue
        }
        commands.merge(other.commands, uniquingKeysWith: +)
        clients.merge(other.clients, uniquingKeysWith: +)
        tools.merge(other.tools, uniquingKeysWith: +)
        for (key, value) in other.operations { operations[key, default: .init()].merge(value) }
        for (key, value) in other.routes { routes[key, default: .init()].merge(value) }
        for (key, value) in other.endpoints { endpoints[key, default: .init()].merge(value) }
        throughput.merge(other.throughput)
        waitSeconds.merge(other.waitSeconds)
        latencyMS.merge(other.latencyMS)
    }

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.userInfo[AnalyticsDistribution.export] = true
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public func csv() -> Data {
        var rows = ["category,key,metric,value", "app,runtime,uptimeSeconds,\(uptimeSeconds)",
                    "app,runtime,activeSeconds,\(activeSeconds)"]
        for (group, values) in [("count", counters), ("command", commands), ("client", clients), ("tool", tools)] {
            for key in values.keys.sorted() { rows.append("\(group),\(key),count,\(values[key]!)") }
        }
        func distribution(_ name: String, _ d: AnalyticsDistribution) {
            rows += ["\(name),average,\(d.average)", "\(name),p50,\(d.percentile(0.5))",
                     "\(name),p95,\(d.percentile(0.95))", "\(name),peak,\(d.peak)"]
        }
        distribution("app,MBps", throughput)
        distribution("queue,waitSeconds", waitSeconds)
        distribution("automation,latencyMS", latencyMS)
        for (group, values) in [("operation", operations), ("route", routes), ("endpoint", endpoints)] {
            for key in values.keys.sorted() {
                let v = values[key]!
                rows += ["\(group),\(key),bytes,\(v.bytes)", "\(group),\(key),items,\(v.items)"]
                distribution("\(group),\(key).MBps", v.speed)
            }
        }
        return Data((rows.joined(separator: "\r\n") + "\r\n").utf8)
    }
}

/// All history is confined to one serial queue. Only typed counters, built-in command and
/// tool identifiers, and pseudonymous endpoints cross the persistence boundary.
public final class AnalyticsStore: @unchecked Sendable {
    private struct History: Codable {
        var days: [Date: AnalyticsReport] = [:]
        var recent: [AnalyticsCall] = []
        var salt = UUID()
    }
    private let queue = DispatchQueue(label: "io.wsagency.analytics", qos: .utility)
    private let url: URL
    private let calendar: Calendar
    private let now: @Sendable () -> Date
    private var history = History()
    // The recording gate is independent of disk I/O. Queue admission never waits for a save.
    private let gate = NSLock()
    private var enabled: Bool
    private var generation = UUID()
    var recordingGeneration: UUID? { gate.withLock { enabled ? generation : nil } }
    private var retention: AnalyticsRetention
    private var dirty = false
    private var scheduled = false

    public init(url: URL, isEnabled: Bool = true, retention: AnalyticsRetention = .quarter,
                calendar: Calendar = .current, now: @escaping @Sendable () -> Date = { Date() }) {
        self.url = url
        enabled = isEnabled
        self.retention = retention
        self.calendar = calendar
        self.now = now
        queue.async { [self] in
            if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(History.self, from: data) {
                history = saved
                prune()
            }
        }
    }

    public var isEnabled: Bool {
        get { gate.withLock { enabled } }
        set {
            queue.sync {
                gate.withLock {
                    if enabled != newValue { generation = UUID() }
                    enabled = newValue
                }
                if !newValue { try? save() }
            }
        }
    }

    public func configure(enabled: Bool, retention: AnalyticsRetention) {
        isEnabled = enabled
        queue.sync {
            self.retention = retention
            prune()
        }
    }

    private func cutoff(_ days: Int) -> Date {
        days == 0 ? .distantPast : calendar.date(byAdding: .day, value: 1 - days, to: calendar.startOfDay(for: now()))!
    }

    private func prune() {
        let boundary = cutoff(retention.rawValue)
        let before = history.days.count + history.recent.count
        history.days = history.days.filter { $0.key >= boundary }
        history.recent.removeAll { $0.time < boundary }
        if before != history.days.count + history.recent.count { scheduleSave() }
    }

    private func scheduleSave() {
        dirty = true
        guard !scheduled else { return }
        scheduled = true
        queue.asyncAfter(deadline: .now() + 2) { [self] in
            scheduled = false
            try? save()
        }
    }

    private func save() throws {
        guard dirty else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(history).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        dirty = false
    }

    public func flush() throws { try queue.sync { try save() } }

    public func reset() throws {
        try queue.sync {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            gate.withLock { generation = UUID() }
            history = History()
            dirty = false
        }
    }

    public func report(_ range: AnalyticsRange) -> AnalyticsReport {
        queue.sync {
            prune()
            let boundary = cutoff(range.rawValue)
            var report = AnalyticsReport()
            for (day, value) in history.days where day >= boundary { report.merge(value) }
            report.recent = history.recent.filter { $0.time >= boundary }
            return report
        }
    }

    private func update(at time: Date? = nil, recent: AnalyticsCall? = nil, generation expected: UUID? = nil,
                        _ body: @escaping @Sendable (inout AnalyticsReport, UUID) -> Void) {
        guard let token = recordingGeneration, expected == nil || token == expected else { return }
        let date = time ?? now()
        queue.async { [self] in
            guard gate.withLock({ generation == token }) else { return }
            let day = calendar.startOfDay(for: date)
            if history.days[day] == nil { prune() }
            if let recent {
                history.recent.insert(recent, at: 0)
                if history.recent.count > 50 { history.recent.removeLast() }
            }
            let salt = history.salt
            body(&history.days[day, default: .init()], salt)
            scheduleSave()
        }
    }

    public func record(_ counter: AnalyticsCounter, count: Int = 1) {
        update { day, _ in day.count(counter, count) }
    }

    private static let builtIns = Set(BuiltInCommands.definitions.map(\.id))

    public func recordCommand(_ id: CommandID) {
        guard Self.builtIns.contains(id) else { return }
        update { day, _ in day.commands[id.rawValue, default: 0] += 1 }
    }

    public func recordRuntime(from start: Date, to end: Date, active: Bool) {
        var cursor = start
        while cursor < end, let day = calendar.dateInterval(of: .day, for: cursor) {
            let stop = min(end, day.end)
            let seconds = stop.timeIntervalSince(cursor)
            update(at: cursor) { day, _ in
                day.uptimeSeconds += seconds
                if active { day.activeSeconds += seconds }
            }
            cursor = stop
        }
    }

    func recordSearch(visited: Int, generation: UUID) {
        update(generation: generation) { day, _ in day.count(.searched, visited) }
    }

    func recordCall(_ call: AnalyticsCall, method: AutomationMethod, inspected: Int, generation: UUID? = nil) {
        update(at: call.time, recent: call, generation: generation) { day, _ in
            day.count(.calls)
            day.clients[call.client.rawValue, default: 0] += 1
            day.tools[call.tool, default: 0] += 1
            day.latencyMS.add(call.milliseconds)
            switch method {
            case .operationTrash: day.count(.trash)
            case .operationDelete: day.count(.delete)
            default:
                switch method.descriptor.tier {
                case .read: day.count(.read)
                case .view: day.count(.view)
                case .mutating: day.count(.mutating)
                }
            }
            if inspected > 0 { day.count(.inspected, inspected) }
            if call.outcome != .success { day.count(.toolErrors) }
            switch call.outcome {
            case .commandBlocked: day.count(.commandBlocks)
            case .protectedLocation: day.count(.protectedBlocks)
            case .denied: day.count(.permissionBlocks)
            case .timeout: day.count(.timeouts)
            default: break
            }
        }
    }

    func recordTransfer(_ sample: AnalyticsTransfer, generation: UUID? = nil,
                        classify: @escaping @Sendable (inout AnalyticsTransfer) -> Void = { _ in }) {
        update(generation: generation) { day, salt in
            var job = sample
            if job.items > 0 { classify(&job) }
            if let wait = job.wait {
                day.count(.jobs)
                day.waitSeconds.add(wait)
            }
            if job.cancelled { day.count(.cancellations) }
            if job.errors > 0 { day.count(.errors, job.errors) }
            for (key, n) in job.counts { day.count(key, n) }
            guard let operation = job.operation, job.items > 0 else { return }
            var value = AnalyticsVolume(items: job.items, bytes: job.bytes)
            if job.seconds > 0, job.bytes > 0, operation != .trash, operation != .delete {
                let speed = Double(job.bytes) / job.seconds / 1_000_000
                value.speed.add(speed)
                day.throughput.add(speed)
            }
            day.operations[operation.rawValue, default: .init()].merge(value)
            day.routes[job.route.rawValue, default: .init()].merge(value)
            for endpoint in job.endpoints {
                day.endpoints[endpoint.identifier(salt: salt), default: .init()].merge(value)
            }
            if job.agent {
                switch operation {
                case .copy: day.count(.agentCopyBytes, Int(clamping: job.bytes))
                case .move: day.count(.agentMoveBytes, Int(clamping: job.bytes))
                case .pack, .extract: day.count(.agentArchiveBytes, Int(clamping: job.bytes))
                case .trash: day.count(.agentTrashItems, job.items)
                default: break
                }
            }
        }
    }
}
