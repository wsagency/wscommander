import Foundation

public struct ThumbnailCacheKey: Hashable, Sendable {
    public let url: URL
    public let modifiedAt: Date?
    public let size: UInt64?

    public init(url: URL, modifiedAt: Date?, size: UInt64?) {
        self.url = url.standardizedFileURL
        self.modifiedAt = modifiedAt
        self.size = size
    }
}

public struct ThumbnailLRUCache: Sendable {
    public let maximumEntries: Int
    private var values: [ThumbnailCacheKey: Data] = [:]
    private var recency: [ThumbnailCacheKey] = []

    public init(maximumEntries: Int) {
        self.maximumEntries = max(0, maximumEntries)
    }

    public var count: Int { values.count }

    public mutating func value(for key: ThumbnailCacheKey) -> Data? {
        guard let value = values[key] else { return nil }
        recency.removeAll { $0 == key }
        recency.append(key)
        return value
    }

    public mutating func insert(_ value: Data, for key: ThumbnailCacheKey) {
        guard maximumEntries > 0 else { return }
        values[key] = value
        recency.removeAll { $0 == key }
        recency.append(key)
        while recency.count > maximumEntries {
            values.removeValue(forKey: recency.removeFirst())
        }
    }

    public mutating func removeAll() {
        values.removeAll(keepingCapacity: false)
        recency.removeAll(keepingCapacity: false)
    }
}
