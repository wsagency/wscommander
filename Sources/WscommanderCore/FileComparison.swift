import Darwin
import Foundation

/// Errors returned when comparing binary or text files.
public enum FileComparisonError: Error, LocalizedError, Sendable {
    case notRegularFile(String)
    case textTooLarge
    case invalidText

    public var errorDescription: String? {
        switch self {
        case .notRegularFile(let path): return String(localized: "Not a regular file: \(path)", bundle: .main, comment: "File comparison error when an input is not a regular file.")
        case .textTooLarge: return String(localized: "Text comparison exceeds configured size or edit-distance limits.", bundle: .main, comment: "File comparison error when text is too large for configured limits.")
        case .invalidText: return String(localized: "Unable to decode text input.", bundle: .main, comment: "File comparison error when a text input cannot be decoded.")
        }
    }
}

/// The result of comparing two binary files.
public struct BinaryComparisonResult: Sendable, Equatable {
    public let identical: Bool
    public let firstDifference: UInt64?
    public let leftSize: UInt64
    public let rightSize: UInt64
}

/// Classification of a line in a text comparison.
public enum TextLineKind: Sendable, Equatable {
    case equal
    case inserted
    case deleted
    case changed
}

/// One line in an ordered text diff.
public struct TextDiffLine: Sendable, Equatable {
    public let kind: TextLineKind
    public let left: String?
    public let right: String?

    public init(kind: TextLineKind, left: String?, right: String?) {
        self.kind = kind
        self.left = left
        self.right = right
    }
}

/// Options and resource limits for text comparison.
public struct TextComparisonOptions: Sendable, Equatable {
    public var ignoreWhitespace: Bool
    public var ignoreCase: Bool
    public var maxBytes: Int
    public var maxEditDistance: Int

    public init(
        ignoreWhitespace: Bool = false,
        ignoreCase: Bool = false,
        maxBytes: Int = 10 * 1024 * 1024,
        maxEditDistance: Int = 4096
    ) {
        self.ignoreWhitespace = ignoreWhitespace
        self.ignoreCase = ignoreCase
        self.maxBytes = maxBytes
        self.maxEditDistance = maxEditDistance
    }
}


/// Compares regular files using streaming binary or bounded text algorithms.
public struct FileComparison {
    private static let bufferSize = 64 * 1024

    /// Compares files byte-for-byte and reports the first differing byte offset.
    public static func binary(_ left: URL, _ right: URL) throws -> BinaryComparisonResult {
        let leftDescriptor = try openRegular(left)
        defer { _ = close(leftDescriptor) }
        let rightDescriptor = try openRegular(right)
        defer { _ = close(rightDescriptor) }

        var leftInfo = stat()
        var rightInfo = stat()
        guard fstat(leftDescriptor, &leftInfo) == 0,
              fstat(rightDescriptor, &rightInfo) == 0 else {
            throw CorePOSIXError(errno)
        }

        let leftBuffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 1)
        let rightBuffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 1)
        defer {
            leftBuffer.deallocate()
            rightBuffer.deallocate()
        }

        var offset: UInt64 = 0
        while true {
            try Task.checkCancellation()
            let leftCount = try readFully(leftDescriptor, into: leftBuffer, capacity: bufferSize)
            let rightCount = try readFully(rightDescriptor, into: rightBuffer, capacity: bufferSize)
            let commonCount = min(leftCount, rightCount)

            for index in 0..<commonCount {
                let leftByte = leftBuffer.load(fromByteOffset: index, as: UInt8.self)
                let rightByte = rightBuffer.load(fromByteOffset: index, as: UInt8.self)
                if leftByte != rightByte {
                    return BinaryComparisonResult(
                        identical: false,
                        firstDifference: offset + UInt64(index),
                        leftSize: UInt64(leftInfo.st_size),
                        rightSize: UInt64(rightInfo.st_size)
                    )
                }
            }

            if leftCount != rightCount || leftCount == 0 {
                let identical = leftCount == rightCount && leftInfo.st_size == rightInfo.st_size
                let difference = identical ? nil : offset + UInt64(commonCount)
                return BinaryComparisonResult(
                    identical: identical,
                    firstDifference: difference,
                    leftSize: UInt64(leftInfo.st_size),
                    rightSize: UInt64(rightInfo.st_size)
                )
            }
            offset += UInt64(leftCount)
        }
    }

    /// Compares UTF-8 text (falling back to ISO Latin-1) using a bounded Myers diff.
    public static func text(
        _ left: URL,
        _ right: URL,
        options: TextComparisonOptions = TextComparisonOptions()
    ) throws -> [TextDiffLine] {
        guard options.maxBytes >= 0, options.maxEditDistance >= 0 else {
            throw FileComparisonError.textTooLarge
        }
        let leftData = try readBounded(left, limit: options.maxBytes)
        let rightData = try readBounded(right, limit: options.maxBytes)
        let leftLines = try decodeLines(leftData)
        let rightLines = try decodeLines(rightData)

        func normalized(_ line: String) -> String {
            var value = options.ignoreWhitespace ? line.filter { !$0.isWhitespace } : line
            if options.ignoreCase { value = value.lowercased() }
            return value
        }

        let leftKeys = leftLines.map(normalized)
        let rightKeys = rightLines.map(normalized)
        return try myersDiff(
            leftLines,
            rightLines,
            leftKeys: leftKeys,
            rightKeys: rightKeys,
            maximumEditDistance: options.maxEditDistance
        )
    }

    private static func myersDiff(
        _ left: [String],
        _ right: [String],
        leftKeys: [String],
        rightKeys: [String],
        maximumEditDistance: Int
    ) throws -> [TextDiffLine] {
        let leftCount = left.count
        let rightCount = right.count
        let maximumDistance = min(leftCount + rightCount, maximumEditDistance)
        let offset = maximumDistance + 1
        let vectorWidth = 2 * maximumDistance + 3
        var vector = Array(repeating: -1, count: vectorWidth)
        vector[offset + 1] = 0
        var trace: [[Int]] = []
        var foundDistance: Int?

        if leftCount + rightCount == 0 {
            foundDistance = 0
        } else {
            for distance in 0...maximumDistance {
                var reachedEnd = false
                for diagonal in stride(from: -distance, through: distance, by: 2) {
                    let index = offset + diagonal
                    let previousX: Int
                    if diagonal == -distance ||
                        (diagonal != distance && vector[index - 1] < vector[index + 1]) {
                        previousX = vector[index + 1]
                    } else {
                        previousX = vector[index - 1] + 1
                    }
                    var x = previousX
                    var y = x - diagonal
                    while x < leftCount && y < rightCount && leftKeys[x] == rightKeys[y] {
                        x += 1
                        y += 1
                    }
                    vector[index] = x
                    if x >= leftCount && y >= rightCount {
                        reachedEnd = true
                        break
                    }
                }
                trace.append(vector)
                if reachedEnd {
                    foundDistance = distance
                    break
                }
            }
        }
        guard let editDistance = foundDistance else { throw FileComparisonError.textTooLarge }

        var x = leftCount
        var y = rightCount
        var operations: [TextDiffLine] = []
        if editDistance > 0 {
            for distance in stride(from: editDistance, through: 1, by: -1) {
                let previous = trace[distance - 1]
                let diagonal = x - y
                let index = offset + diagonal
                let previousDiagonal: Int
                if diagonal == -distance ||
                    (diagonal != distance && previous[index - 1] < previous[index + 1]) {
                    previousDiagonal = diagonal + 1
                } else {
                    previousDiagonal = diagonal - 1
                }
                let previousX = previous[offset + previousDiagonal]
                let previousY = previousX - previousDiagonal
                while x > previousX && y > previousY {
                    x -= 1
                    y -= 1
                    operations.append(TextDiffLine(kind: .equal, left: left[x], right: right[y]))
                }
                if x == previousX {
                    y -= 1
                    operations.append(TextDiffLine(kind: .inserted, left: nil, right: right[y]))
                } else {
                    x -= 1
                    operations.append(TextDiffLine(kind: .deleted, left: left[x], right: nil))
                }
            }
        }
        while x > 0 && y > 0 {
            x -= 1
            y -= 1
            operations.append(TextDiffLine(kind: .equal, left: left[x], right: right[y]))
        }
        while x > 0 {
            x -= 1
            operations.append(TextDiffLine(kind: .deleted, left: left[x], right: nil))
        }
        while y > 0 {
            y -= 1
            operations.append(TextDiffLine(kind: .inserted, left: nil, right: right[y]))
        }
        operations.reverse()
        return classifyChanges(in: operations)
    }

    private static func classifyChanges(in operations: [TextDiffLine]) -> [TextDiffLine] {
        var result: [TextDiffLine] = []
        var index = 0
        while index < operations.count {
            guard operations[index].kind == .deleted else {
                result.append(operations[index])
                index += 1
                continue
            }

            var deletions: [TextDiffLine] = []
            while index < operations.count && operations[index].kind == .deleted {
                deletions.append(operations[index])
                index += 1
            }
            var insertions: [TextDiffLine] = []
            while index < operations.count && operations[index].kind == .inserted {
                insertions.append(operations[index])
                index += 1
            }

            let changedCount = min(deletions.count, insertions.count)
            for lineIndex in 0..<changedCount {
                result.append(TextDiffLine(
                    kind: .changed,
                    left: deletions[lineIndex].left,
                    right: insertions[lineIndex].right
                ))
            }
            if deletions.count > changedCount {
                result.append(contentsOf: deletions.dropFirst(changedCount))
            }
            if insertions.count > changedCount {
                result.append(contentsOf: insertions.dropFirst(changedCount))
            }
        }
        return result
    }

    private static func decodeLines(_ data: Data) throws -> [String] {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw FileComparisonError.invalidText
        }
        let lines = text.components(separatedBy: .newlines)
        if text.hasSuffix("\n") || text.hasSuffix("\r") {
            return Array(lines.dropLast())
        }
        return lines
    }

    private static func readBounded(_ url: URL, limit: Int) throws -> Data {
        let descriptor = try openRegular(url)
        defer { _ = close(descriptor) }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 1)
        defer { buffer.deallocate() }
        var data = Data()

        while true {
            try Task.checkCancellation()
            let count = read(descriptor, buffer, bufferSize)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw CorePOSIXError(errno)
            }
            guard data.count <= limit - count else { throw FileComparisonError.textTooLarge }
            data.append(buffer.assumingMemoryBound(to: UInt8.self), count: count)
        }
        return data
    }

    private static func readFully(_ descriptor: Int32, into buffer: UnsafeMutableRawPointer, capacity: Int) throws -> Int {
        var bytesRead = 0
        while bytesRead < capacity {
            try Task.checkCancellation()
            let count = read(descriptor, buffer.advanced(by: bytesRead), capacity - bytesRead)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw CorePOSIXError(errno)
            }
            bytesRead += count
        }
        return bytesRead
    }

    private static func openRegular(_ url: URL) throws -> Int32 {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw CorePOSIXError(errno) }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw FileComparisonError.notRegularFile(url.path)
        }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw CorePOSIXError(errno) }
        return descriptor
    }
}
