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
    private static let bufferSize = 256 * 1024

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

            if commonCount > 0 && Darwin.memcmp(leftBuffer, rightBuffer, commonCount) != 0 {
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

        var identifiers: [String: Int] = [:]
        func identifier(_ line: String) -> Int {
            let key = normalized(line)
            if let existing = identifiers[key] { return existing }
            let next = identifiers.count
            identifiers[key] = next
            return next
        }
        let leftKeys = leftLines.map(identifier)
        let rightKeys = rightLines.map(identifier)
        return try myersDiff(
            leftLines,
            rightLines,
            leftKeys: leftKeys,
            rightKeys: rightKeys,
            maximumEditDistance: options.maxEditDistance
        )
    }

    // A Git blob can be absent, empty or lack its final LF. Intern raw bytes so that
    // normalization, CRLF and final-newline edits remain visible in repository review.
    static func gitDiff(_ left: Data, _ right: Data) throws -> [TextDiffLine] {
        var ids = [Data: Int]()
        func lines(_ data: Data) throws -> ([String], [Int]) {
            guard data.count <= 2 * 1024 * 1024 else { throw FileComparisonError.textTooLarge }
            guard !data.contains(0) else { throw FileComparisonError.invalidText }
            var lines = [String](), keys = [Int]()
            var start = data.startIndex
            while start < data.endIndex {
                try Task.checkCancellation()
                let lf = data[start...].firstIndex(of: 10)
                let end = lf.map { $0 + 1 } ?? data.endIndex
                guard lines.count < 50_000, end - start <= 16_384 else { throw FileComparisonError.textTooLarge }
                let bytes = data[start..<end]
                guard var line = String(data: bytes, encoding: .utf8) else { throw FileComparisonError.invalidText }
                if lf != nil {
                    line.removeLast()
                    if bytes.dropLast().last == 13 { line += "␍" }
                } else {
                    line += " ␄"
                }
                if ids[bytes] == nil { ids[bytes] = ids.count }
                keys.append(ids[bytes]!)
                lines.append(line)
                start = end
            }
            return (lines, keys)
        }
        let a = try lines(left), b = try lines(right)
        return try myersDiff(a.0, b.0, leftKeys: a.1, rightKeys: b.1, maximumEditDistance: 4096)
    }

    /// Diffs interned line keys with linear-space bidirectional Myers (Myers 1986, section 4b).
    /// Throws `textTooLarge` when the shortest edit script is longer than `maximumEditDistance`.
    private static func myersDiff(
        _ left: [String],
        _ right: [String],
        leftKeys: [Int],
        rightKeys: [Int],
        maximumEditDistance: Int
    ) throws -> [TextDiffLine] {
        var prefix = 0
        while prefix < leftKeys.count && prefix < rightKeys.count && leftKeys[prefix] == rightKeys[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < leftKeys.count - prefix && suffix < rightKeys.count - prefix &&
                leftKeys[leftKeys.count - 1 - suffix] == rightKeys[rightKeys.count - 1 - suffix] {
            suffix += 1
        }
        let leftEnd = leftKeys.count - suffix
        let rightEnd = rightKeys.count - suffix
        let leftCount = leftEnd - prefix
        let rightCount = rightEnd - prefix

        var differ = LinearMyers(left: leftKeys, right: rightKeys, maximumEditDistance: maximumEditDistance)
        if leftCount > 0 && rightCount > 0 {
            guard let snake = differ.middleSnake(prefix, leftEnd, prefix, rightEnd, limited: true),
                  snake.distance <= maximumEditDistance else {
                throw FileComparisonError.textTooLarge
            }
            differ.edits.reserveCapacity(leftKeys.count + rightKeys.count)
            for index in 0..<prefix { differ.edits.append(.equal(index, index)) }
            differ.diff(prefix, snake.startX, prefix, snake.startY)
            for step in 0..<(snake.endX - snake.startX) {
                differ.edits.append(.equal(snake.startX + step, snake.startY + step))
            }
            differ.diff(snake.endX, leftEnd, snake.endY, rightEnd)
        } else {
            guard leftCount + rightCount <= maximumEditDistance else { throw FileComparisonError.textTooLarge }
            for index in 0..<prefix { differ.edits.append(.equal(index, index)) }
            for index in prefix..<leftEnd { differ.edits.append(.delete(index)) }
            for index in prefix..<rightEnd { differ.edits.append(.insert(index)) }
        }
        for step in 0..<suffix { differ.edits.append(.equal(leftEnd + step, rightEnd + step)) }

        // Each run of edits between equal lines is listed as its deletions, then its insertions,
        // so that `classifyChanges` pairs them into changed lines.
        var operations: [TextDiffLine] = []
        operations.reserveCapacity(differ.edits.count)
        var deletions: [TextDiffLine] = []
        var insertions: [TextDiffLine] = []
        func flushGap() {
            operations.append(contentsOf: deletions)
            operations.append(contentsOf: insertions)
            deletions.removeAll(keepingCapacity: true)
            insertions.removeAll(keepingCapacity: true)
        }
        for edit in differ.edits {
            switch edit {
            case .equal(let x, let y):
                flushGap()
                operations.append(TextDiffLine(kind: .equal, left: left[x], right: right[y]))
            case .delete(let x):
                deletions.append(TextDiffLine(kind: .deleted, left: left[x], right: nil))
            case .insert(let y):
                insertions.append(TextDiffLine(kind: .inserted, left: nil, right: right[y]))
            }
        }
        flushGap()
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

private enum LineEdit {
    case equal(Int, Int)
    case delete(Int)
    case insert(Int)
}

/// Linear-space bidirectional Myers diff over interned line identifiers. The forward and
/// backward furthest-reaching vectors are sized once for the top-level search; every
/// subproblem's edit distance is at most the top-level distance, so they fit.
private struct LinearMyers {
    struct Snake {
        let startX: Int
        let startY: Int
        let endX: Int
        let endY: Int
        let distance: Int
    }

    let left: [Int]
    let right: [Int]
    let depthLimit: Int
    let offset: Int
    var forward: [Int]
    var backward: [Int]
    var edits: [LineEdit] = []

    init(left: [Int], right: [Int], maximumEditDistance: Int) {
        self.left = left
        self.right = right
        let natural = (left.count + right.count) / 2 + (left.count + right.count) % 2
        let bounded = maximumEditDistance / 2 + maximumEditDistance % 2
        depthLimit = min(natural, bounded)
        offset = depthLimit + 1
        forward = Array(repeating: -1, count: 2 * depthLimit + 3)
        backward = Array(repeating: -1, count: 2 * depthLimit + 3)
    }

    /// Finds the middle snake of `left[leftStart..<leftEnd]` and `right[rightStart..<rightEnd]`,
    /// both non-empty, in absolute coordinates. With `limited`, returns nil when the edit
    /// distance cannot fit the configured maximum.
    mutating func middleSnake(
        _ leftStart: Int, _ leftEnd: Int, _ rightStart: Int, _ rightEnd: Int, limited: Bool
    ) -> Snake? {
        let n = leftEnd - leftStart
        let m = rightEnd - rightStart
        let delta = n - m
        let odd = delta & 1 != 0
        let natural = (n + m) / 2 + (n + m) % 2
        let maximumDepth = limited ? min(natural, depthLimit) : natural
        forward[offset + 1] = 0
        backward[offset + 1] = 0

        for depth in 0...maximumDepth {
            for diagonal in stride(from: -depth, through: depth, by: 2) {
                let index = offset + diagonal
                var x: Int
                if diagonal == -depth || (diagonal != depth && forward[index - 1] < forward[index + 1]) {
                    x = forward[index + 1]
                } else {
                    x = forward[index - 1] + 1
                }
                var y = x - diagonal
                let startX = x
                let startY = y
                while x < n && y < m && left[leftStart + x] == right[rightStart + y] {
                    x += 1
                    y += 1
                }
                forward[index] = x
                let reverseDiagonal = delta - diagonal
                if odd && reverseDiagonal >= -(depth - 1) && reverseDiagonal <= depth - 1 &&
                    x + backward[offset + reverseDiagonal] >= n {
                    return Snake(
                        startX: leftStart + startX, startY: rightStart + startY,
                        endX: leftStart + x, endY: rightStart + y,
                        distance: 2 * depth - 1
                    )
                }
            }
            for diagonal in stride(from: -depth, through: depth, by: 2) {
                let index = offset + diagonal
                var x: Int
                if diagonal == -depth || (diagonal != depth && backward[index - 1] < backward[index + 1]) {
                    x = backward[index + 1]
                } else {
                    x = backward[index - 1] + 1
                }
                var y = x - diagonal
                let startX = x
                let startY = y
                while x < n && y < m && left[leftEnd - 1 - x] == right[rightEnd - 1 - y] {
                    x += 1
                    y += 1
                }
                backward[index] = x
                let forwardDiagonal = delta - diagonal
                if !odd && forwardDiagonal >= -depth && forwardDiagonal <= depth &&
                    x + forward[offset + forwardDiagonal] >= n {
                    return Snake(
                        startX: leftEnd - x, startY: rightEnd - y,
                        endX: leftEnd - startX, endY: rightEnd - startY,
                        distance: 2 * depth
                    )
                }
            }
        }
        return nil
    }

    /// Appends the shortest edit script of the two ranges to `edits`, in order.
    mutating func diff(_ leftStart: Int, _ leftEnd: Int, _ rightStart: Int, _ rightEnd: Int) {
        var leftStart = leftStart
        var rightStart = rightStart
        var leftEnd = leftEnd
        var rightEnd = rightEnd
        while leftStart < leftEnd && rightStart < rightEnd && left[leftStart] == right[rightStart] {
            edits.append(.equal(leftStart, rightStart))
            leftStart += 1
            rightStart += 1
        }
        var suffix = 0
        while leftStart < leftEnd && rightStart < rightEnd && left[leftEnd - 1] == right[rightEnd - 1] {
            leftEnd -= 1
            rightEnd -= 1
            suffix += 1
        }

        if leftStart == leftEnd || rightStart == rightEnd {
            for index in leftStart..<leftEnd { edits.append(.delete(index)) }
            for index in rightStart..<rightEnd { edits.append(.insert(index)) }
        } else if let snake = middleSnake(leftStart, leftEnd, rightStart, rightEnd, limited: false) {
            diff(leftStart, snake.startX, rightStart, snake.startY)
            for step in 0..<(snake.endX - snake.startX) {
                edits.append(.equal(snake.startX + step, snake.startY + step))
            }
            diff(snake.endX, leftEnd, snake.endY, rightEnd)
        }

        for step in 0..<suffix { edits.append(.equal(leftEnd + step, rightEnd + step)) }
    }
}
