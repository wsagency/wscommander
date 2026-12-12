import Darwin
import Foundation

public enum BatchRenameTextTransform: String, CaseIterable, Equatable, Codable, Sendable {
    case keep
    case uppercase
    case lowercase
    case firstLetter
    case firstWords

    fileprivate func apply(to value: String) -> String {
        switch self {
        case .keep: return value
        case .uppercase: return value.uppercased()
        case .lowercase: return value.lowercased()
        case .firstLetter:
            guard let first = value.first else { return value }
            return String(first).uppercased() + value.dropFirst().lowercased()
        case .firstWords:
            var startsWord = true
            var result = ""
            result.reserveCapacity(value.utf8.count)
            for character in value {
                if character.isLetter {
                    result.append(contentsOf: startsWord ? String(character).uppercased() : String(character).lowercased())
                    startsWord = false
                } else {
                    result.append(character)
                    if !character.isNumber { startsWord = true }
                }
            }
            return result
        }
    }
    }

public struct BatchRenameCounter: Equatable, Codable, Sendable {
    public let start: Int64
    public let step: Int64
    public let zeroPaddingWidth: Int
    public let resetForEachFolder: Bool

    public init(start: Int64 = 1, step: Int64 = 1, zeroPaddingWidth: Int = 0, resetForEachFolder: Bool = false) {
        self.start = start
        self.step = step
        self.zeroPaddingWidth = zeroPaddingWidth
        self.resetForEachFolder = resetForEachFolder
    }
}

public enum BatchRenamePreviewOrder: String, Codable, CaseIterable, Sendable {
    case paneOrder
    case name
    case modificationDate
    case size
}

public struct BatchRenameReplacementPair: Codable, Equatable, Sendable {
    public let search: String
    public let replacement: String
    public init(search: String, replacement: String) {
        self.search = search
        self.replacement = replacement
    }
}
public struct BatchRenameRules: Equatable, Codable, Sendable {
    public let find: String
    public let replace: String
    public let prefix: String
    public let suffix: String
    public let basenameTransform: BatchRenameTextTransform
    public let extensionTransform: BatchRenameTextTransform
    public let counter: BatchRenameCounter?
    public let appendsCounter: Bool
    public let nameMask: String?
    public let extensionMask: String?
    public let replacementPairs: [BatchRenameReplacementPair]
    public let usesRegularExpressions: Bool
    public let isCaseSensitive: Bool
    public let replacesFirstOnly: Bool
    public let includesExtension: Bool
    public let previewOrder: BatchRenamePreviewOrder
    public init(
        find: String = "",
        replace: String = "",
        prefix: String = "",
        suffix: String = "",
        basenameTransform: BatchRenameTextTransform = .keep,
        extensionTransform: BatchRenameTextTransform = .keep,
        counter: BatchRenameCounter? = nil,
        appendsCounter: Bool? = nil,
        nameMask: String? = nil,
        extensionMask: String? = nil,
        replacementPairs: [BatchRenameReplacementPair] = [],
        usesRegularExpressions: Bool = false,
        isCaseSensitive: Bool = true,
        replacesFirstOnly: Bool = false,
        includesExtension: Bool = false,
        previewOrder: BatchRenamePreviewOrder = .paneOrder
    ) {
        self.find = find
        self.replace = replace
        self.prefix = prefix
        self.suffix = suffix
        self.basenameTransform = basenameTransform
        self.extensionTransform = extensionTransform
        self.appendsCounter = appendsCounter ?? (counter != nil)
        self.counter = counter
        self.nameMask = nameMask
        self.extensionMask = extensionMask
        self.replacementPairs = replacementPairs
        self.usesRegularExpressions = usesRegularExpressions
        self.isCaseSensitive = isCaseSensitive
        self.replacesFirstOnly = replacesFirstOnly
        self.includesExtension = includesExtension
        self.previewOrder = previewOrder
    }
}

public enum BatchRenameMask {
    public static func expand(_ mask: String, name: String, fileExtension: String, parent: String, grandparent: String, counter: String, counterIndex: Int = 0, date: Date = Date(), calendar: Calendar = .current, timeZone: TimeZone = .current) throws -> String {
        let chars = Array(mask)
        var result = ""
        var index = 0
        var transform: BatchRenameTextTransform = .keep
        let components = calendar.dateComponents(in: timeZone, from: date)
        while index < chars.count {
            if chars[index] == "[", index + 2 < chars.count, chars[index + 1] == "[", chars[index + 2] == "]" {
                result.append("[")
                index += 3
                continue
            }
            if chars[index] == "[", index + 2 < chars.count, chars[index + 1] == "]", chars[index + 2] == "]" {
                result.append("]")
                index += 3
                continue
            }
            if chars[index] != "[" {
                var end = index + 1
                while end < chars.count, chars[end] != "[" { end += 1 }
                result += transform.apply(to: String(chars[index..<end]))
                index = end
                continue
            }
            guard let close = chars[(index + 1)...].firstIndex(of: "]") else { throw BatchRenameMaskError(String(localized: "Unclosed placeholder at character \(index + 1).", bundle: .main, comment: "Batch rename error.")) }
            let token = String(chars[(index + 1)..<close])
            let value: String
            switch token {
            case "U": transform = .uppercase; index = close + 1; continue
            case "L": transform = .lowercase; index = close + 1; continue
            case "F": transform = .firstWords; index = close + 1; continue
            case "O": transform = .keep; index = close + 1; continue
            case "N", "E": value = token == "N" ? name : fileExtension
            case "A": value = name + (fileExtension.isEmpty ? "" : "." + fileExtension)
            case "P": value = parent
            case "G": value = grandparent
            case "C": value = counter
            case let token where token.first == "C": value = try counterValue(String(token.dropFirst()), fallback: counter, index: counterIndex)
            case "Y": value = String(format: "%04d", components.year ?? 0)
            case "y": value = String(format: "%02d", (components.year ?? 0) % 100)
            case "M": value = String(format: "%02d", components.month ?? 0)
            case "D": value = String(format: "%02d", components.day ?? 0)
            case "h": value = String(format: "%02d", components.hour ?? 0)
            case "n": value = String(format: "%02d", components.minute ?? 0)
            case "s": value = String(format: "%02d", components.second ?? 0)
            case "d", "t":
                let formatter = DateFormatter()
                formatter.locale = .current
                formatter.calendar = calendar
                formatter.timeZone = timeZone
                formatter.dateStyle = token == "d" ? .short : .none
                formatter.timeStyle = token == "t" ? .short : .none
                value = formatter.string(from: date).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            default:
                if token.first == "N" || token.first == "E" {
                    let source = token.first == "N" ? name : fileExtension
                    value = try rangedValue(token.dropFirst(), source: source)
                } else { throw BatchRenameMaskError(String(localized: "Unknown or malformed placeholder [\(token)].", bundle: .main, comment: "Batch rename error.")) }
            }
            result += transform.apply(to: value)
            index = close + 1
        }
        return result
    }

    private static func counterValue(_ spec: String, fallback: String, index: Int) throws -> String {
        let parts = spec.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { throw BatchRenameMaskError(String(localized: "Malformed counter placeholder [C\(spec)].", bundle: .main, comment: "Batch rename error.")) }
        let width = parts.count == 2 ? Int(parts[1]) : 0
        guard let width, width >= 0, width <= 64 else { throw BatchRenameMaskError(String(localized: "Malformed counter width in [C\(spec)].", bundle: .main, comment: "Batch rename error.")) }
        let expression = String(parts[0])
        if expression.isEmpty {
            guard let value = Int64(fallback) else { return fallback }
            let raw = String(value)
            let sign = raw.first == "-"
            let digits = sign ? String(raw.dropFirst()) : raw
            return (sign ? "-" : "") + String(repeating: "0", count: max(0, width - digits.count)) + digits
        }
        if let match = expression.range(of: #"^([A-Za-z]+)([+-]\d+)$"#, options: .regularExpression),
           let split = expression[match].firstIndex(where: { $0 == "+" || $0 == "-" }) {
            let letters = String(expression[..<split])
            let step = Int(expression[split...]) ?? 0
            return incrementLetters(letters, by: step * index)
        }
        let pattern = #"^(-?\d+)?([+-]\d+)?$"#
        guard expression.range(of: pattern, options: .regularExpression) != nil else {
            throw BatchRenameMaskError(String(localized: "Malformed counter placeholder [C\(spec)].", bundle: .main, comment: "Batch rename error."))
        }
        let relativeOffset = expression.first == "+" || expression.first == "-"
        let splitAt = relativeOffset ? expression.startIndex : expression.dropFirst().firstIndex(where: { $0 == "+" || $0 == "-" })
        let baseText = relativeOffset ? "" : (splitAt.map { String(expression[..<$0]) } ?? expression)
        let stepText = relativeOffset ? expression : (splitAt.map { String(expression[$0...]) } ?? "")
        let base: Int64
        if baseText.isEmpty { base = Int64(fallback) ?? 0 }
        else if let parsed = Int64(baseText) { base = parsed }
        else { throw BatchRenameMaskError(String(localized: "Counter value is outside the supported range.", bundle: .main, comment: "Batch rename error.")) }
        let step = stepText.isEmpty ? 0 : (Int64(stepText) ?? 0)
        let (delta, multiplyOverflow) = step.multipliedReportingOverflow(by: Int64(relativeOffset ? 1 : index))
        let (value, addOverflow) = base.addingReportingOverflow(delta)
        guard !multiplyOverflow, !addOverflow else { throw BatchRenameMaskError(String(localized: "Counter value is outside the supported range.", bundle: .main, comment: "Batch rename error.")) }
        let raw = String(value)
        let negative = raw.first == "-"
        let digits = negative ? String(raw.dropFirst()) : raw
        return (negative ? "-" : "") + String(repeating: "0", count: max(0, width - digits.count)) + digits
    }

    private static func incrementLetters(_ letters: String, by amount: Int) -> String {
        guard amount > 0 else { return letters }
        var digits = letters.lowercased().unicodeScalars.map { Int($0.value) - 97 }
        var carry = amount
        for position in digits.indices.reversed() {
            let value = digits[position] + carry
            digits[position] = value % 26
            carry = value / 26
            if carry == 0 { break }
        }
        while carry > 0 {
            digits.insert((carry - 1) % 26, at: 0)
            carry = (carry - 1) / 26
        }
        return digits.map { String(UnicodeScalar($0 + 97)!) }.joined()
    }

    private static func rangedValue(_ spec: Substring, source: String) throws -> String {
        let fill: Character? = spec.first == "0" ? "0" : spec.first == " " ? " " : nil
        let text = fill == nil ? String(spec) : String(spec.dropFirst())
        let regex = try! NSRegularExpression(pattern: #"^(-?\d+)(?:-(-?\d*)|,(-?\d+))?$"#)
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              let firstRange = Range(match.range(at: 1), in: text), let start = Int(text[firstRange]) else {
            throw BatchRenameMaskError(String(localized: "Malformed character range [\(spec)].", bundle: .main, comment: "Batch rename error."))
        }
        let chars = Array(source)
        func position(_ value: Int) -> Int { value < 0 ? chars.count + value : max(0, value - 1) }
        let startIndex = min(max(0, position(start)), chars.count)
        let endIndex: Int
        if match.range(at: 2).location != NSNotFound {
            let part = Range(match.range(at: 2), in: text).map { String(text[$0]) } ?? ""
            if part.isEmpty {
                endIndex = chars.count
            } else if let endpoint = Int(part) {
                let endPosition = start < 0 && endpoint > 0 ? -endpoint : endpoint
                endIndex = position(endPosition) + 1
            } else {
                throw BatchRenameMaskError(String(localized: "Malformed character range [\(spec)].", bundle: .main, comment: "Batch rename error."))
            }
        } else if match.range(at: 3).location != NSNotFound {
            let count = Range(match.range(at: 3), in: text).flatMap { Int(text[$0]) } ?? 0
            endIndex = startIndex + count
        } else {
            endIndex = startIndex + 1
        }
        let lower = startIndex
        let upper = min(max(lower, endIndex), chars.count)
        var result = String(chars[lower..<upper])
        if let fill, result.count < max(0, endIndex - startIndex) {
            result = String(repeating: fill, count: max(0, endIndex - startIndex - result.count)) + result
        }
        return result
    }
}

public struct BatchRenameMaskError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}


public struct BatchRenamePair: Equatable, Sendable {
    public let source: URL
    public let destination: URL
    public let newName: String
    public var oldName: String { source.lastPathComponent }

    public init(source: URL, destination: URL) {
        self.source = source.standardizedFileURL
        self.destination = destination
        self.newName = destination.lastPathComponent
    }

    public init(source: URL, newName: String) {
        let standardizedSource = source.standardizedFileURL
        self.source = standardizedSource
        self.destination = standardizedSource.deletingLastPathComponent().appendingPathComponent(newName, isDirectory: false)
        self.newName = newName
    }
}

public enum BatchRenameIssueKind: String, Equatable, Sendable {
    case emptySelection
    case invalidRules
    case invalidName
    case duplicateSource
    case duplicateTarget
    case existingDestination
    case missingSource
    case unreadableDirectory
    case differentDirectory
}

public struct BatchRenameIssue: Equatable, Hashable, Sendable {
    public let kind: BatchRenameIssueKind
    public let pairIndices: [Int]
    public let message: String

    public init(kind: BatchRenameIssueKind, pairIndices: [Int], message: String) {
        self.kind = kind
        self.pairIndices = pairIndices
        self.message = message
    }
}

public struct BatchRenamePlan: Equatable, Sendable {
    public let pairs: [BatchRenamePair]
    public let issues: [BatchRenameIssue]

    public init(pairs: [BatchRenamePair], issues: [BatchRenameIssue] = []) {
        self.pairs = pairs
        self.issues = issues
    }
}

public enum BatchRenameEditedNames {
    public static func parse(_ text: String, expectedCount: Int) throws -> [String] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var names = normalized.components(separatedBy: "\n")
        if normalized.hasSuffix("\n") { names.removeLast() }
        guard names.count == expectedCount else {
            throw BatchRenameMaskError(String(localized: "Edited names contain \(names.count) line(s); exactly \(expectedCount) are required.", bundle: .main, comment: "Batch rename error."))
        }
        if let invalid = names.first(where: { !BatchRenamePlanner.isValidName($0) }) {
            throw BatchRenameMaskError(String(localized: "‘\(invalid)’ is not a valid single filename component.", bundle: .main, comment: "Batch rename error."))
        }
        return names
    }

    public static func applying(_ names: [String], to plan: BatchRenamePlan) -> BatchRenamePlan {
        guard names.count == plan.pairs.count else {
            return BatchRenamePlan(pairs: plan.pairs, issues: plan.issues + [
                BatchRenameIssue(kind: .invalidRules, pairIndices: Array(plan.pairs.indices), message: String(localized: "Edited name count must match the selected item count.", bundle: .main, comment: "Batch rename error."))
            ])
        }
        var issues = plan.issues.filter { $0.kind != .invalidName }
        var pairs = plan.pairs
        for index in names.indices {
            guard BatchRenamePlanner.isValidName(names[index]) else {
                issues.append(BatchRenameIssue(kind: .invalidName, pairIndices: [index], message: String(localized: "‘\(names[index])’ is not a valid single filename component.", bundle: .main, comment: "Batch rename error.")))
                continue
            }
            pairs[index] = BatchRenamePair(source: pairs[index].source, newName: names[index])
        }
        return BatchRenamePlan(pairs: pairs, issues: issues)
    }
}
public enum BatchRenamePlanner {
    private static let maximumCounterWidth = 64

    /// Builds the preview in selection order without reading or mutating the filesystem.
    /// Literal replacement applies to the basename, then prefix/suffix and basename case;
    /// the counter is appended before the separately transformed extension.
    public static func makePlan(selection: [URL], rules: BatchRenameRules) -> BatchRenamePlan {
        guard !selection.isEmpty else {
            return BatchRenamePlan(pairs: [], issues: [BatchRenameIssue(kind: .emptySelection, pairIndices: [], message: String(localized: "Select one or more items to rename.", bundle: .main, comment: "Batch rename error."))])
        }

        var issues: [BatchRenameIssue] = []
        let maskUsesCounter = rules.nameMask?.contains("[C") == true || rules.extensionMask?.contains("[C") == true
        let counter = rules.counter ?? (maskUsesCounter ? BatchRenameCounter() : nil)
        if let counter, !(0...maximumCounterWidth).contains(counter.zeroPaddingWidth) {
            issues.append(BatchRenameIssue(kind: .invalidRules, pairIndices: Array(selection.indices), message: String(localized: "Counter padding width must be between 0 and \(maximumCounterWidth).", bundle: .main, comment: "Batch rename error.")))
        }
        let paddingWidth = counter.map { (0...maximumCounterWidth).contains($0.zeroPaddingWidth) ? $0.zeroPaddingWidth : 0 } ?? 0
        var counterValues: [String?] = Array(repeating: nil, count: selection.count)
        var counterOffsets = Array(selection.indices)
        if let counter {
            var folderOffsets: [String: Int64] = [:]
            for index in selection.indices {
                let folder = selection[index].deletingLastPathComponent().standardizedFileURL.path
                let offset: Int64
                if counter.resetForEachFolder {
                    offset = folderOffsets[folder, default: 0]
                    folderOffsets[folder] = offset + 1
                } else {
                    offset = Int64(index)
                }
                counterOffsets[index] = Int(offset)
                let (increment, multiplyOverflow) = counter.step.multipliedReportingOverflow(by: offset)
                let (value, addOverflow) = counter.start.addingReportingOverflow(increment)
                if multiplyOverflow || addOverflow {
                    issues.append(BatchRenameIssue(kind: .invalidRules, pairIndices: [index], message: String(localized: "The selected counter range exceeds the supported integer range.", bundle: .main, comment: "Batch rename error.")))
                    continue
                }
                counterValues[index] = padded(value, width: paddingWidth)
            }
        }

        var pairs: [BatchRenamePair] = []
        pairs.reserveCapacity(selection.count)
        for (index, source) in selection.enumerated() {
            let name = source.lastPathComponent
            let (base, fileExtension, hasExtension) = split(name)
            let folder = source.deletingLastPathComponent()
            let maskCounter = counterValues[index] ?? ""
            var transformedBase = rules.prefix + base + rules.suffix
            if let mask = rules.nameMask {
                do {
                    transformedBase = try BatchRenameMask.expand(mask, name: base, fileExtension: fileExtension, parent: folder.lastPathComponent, grandparent: folder.deletingLastPathComponent().lastPathComponent, counter: maskCounter, counterIndex: counterOffsets[index])
                } catch {
                    issues.append(BatchRenameIssue(kind: .invalidRules, pairIndices: [index], message: error.localizedDescription))
                }
            } else {
                if rules.appendsCounter, let counterValue = counterValues[index] { transformedBase += counterValue }
            }
            var transformedExtension = fileExtension
            if let mask = rules.extensionMask {
                do {
                    transformedExtension = try BatchRenameMask.expand(mask, name: base, fileExtension: fileExtension, parent: folder.lastPathComponent, grandparent: folder.deletingLastPathComponent().lastPathComponent, counter: maskCounter, counterIndex: counterOffsets[index])
                }
                catch { issues.append(BatchRenameIssue(kind: .invalidRules, pairIndices: [index], message: error.localizedDescription)) }
            }
            let replacements = rules.replacementPairs.isEmpty
                ? (rules.find.isEmpty ? [] : [BatchRenameReplacementPair(search: rules.find, replacement: rules.replace)])
                : rules.replacementPairs
            for replacement in replacements {
                do {
                    transformedBase = try apply(replacement, to: transformedBase, rules: rules)
                    if rules.includesExtension {
                        transformedExtension = try apply(replacement, to: transformedExtension, rules: rules)
                    }
                } catch {
                    issues.append(BatchRenameIssue(kind: .invalidRules, pairIndices: [index], message: error.localizedDescription))
                }
            }
            transformedBase = rules.basenameTransform.apply(to: transformedBase)
            transformedExtension = rules.extensionTransform.apply(to: transformedExtension)
            let newName = hasExtension ? transformedBase + "." + transformedExtension : transformedBase
            if !isValidName(newName) {
                issues.append(BatchRenameIssue(kind: .invalidName, pairIndices: [index], message: String(localized: "‘\(newName)’ is not a valid single filename component.", bundle: .main, comment: "Batch rename error.")))
            }
            pairs.append(BatchRenamePair(source: source, newName: newName))
        }
        return BatchRenamePlan(pairs: pairs, issues: issues)
    }

    private static func apply(_ pair: BatchRenameReplacementPair, to value: String, rules: BatchRenameRules) throws -> String {
        guard !pair.search.isEmpty else { return value }
        if rules.usesRegularExpressions {
            let options: NSRegularExpression.Options = rules.isCaseSensitive ? [] : [.caseInsensitive]
            let expression = try NSRegularExpression(pattern: pair.search, options: options)
            let fullRange = NSRange(value.startIndex..<value.endIndex, in: value)
            let matches = expression.matches(in: value, range: fullRange)
            guard !matches.isEmpty else { return value }
            let selected = rules.replacesFirstOnly ? [matches[0]] : matches
            let result = NSMutableString(string: value)
            for match in selected.reversed() {
                let replacement = expression.replacementString(for: match, in: value, offset: 0, template: pair.replacement)
                result.replaceCharacters(in: match.range, with: replacement)
            }
            return String(result)
        }
        let options: String.CompareOptions = rules.isCaseSensitive ? [] : [.caseInsensitive]
        guard rules.replacesFirstOnly else {
            return value.replacingOccurrences(of: pair.search, with: pair.replacement, options: options)
        }
        guard let range = value.range(of: pair.search, options: options) else { return value }
        var result = value
        result.replaceSubrange(range, with: pair.replacement)
        return result
    }
    private static func split(_ name: String) -> (basename: String, fileExtension: String, hasExtension: Bool) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "", false) }
        let extensionStart = name.index(after: dot)
        return (String(name[..<dot]), String(name[extensionStart...]), true)
    }

    fileprivate static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." &&
        !name.contains("/") && !name.contains(":") && !name.contains("\0")
    }

    private static func padded(_ value: Int64, width: Int) -> String {
        let text = String(value)
        let sign = text.first == "-" ? "-" : ""
        let digits = sign.isEmpty ? text : String(text.dropFirst())
        let zeroCount = max(0, width - sign.count - digits.count)
        return sign + String(repeating: "0", count: zeroCount) + digits
    }
}

public struct BatchRenameIdentity: Hashable, Sendable {
    public let device: UInt64
    public let inode: UInt64

    public init(device: UInt64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }
}

public protocol BatchRenameFileSystem: Sendable {
    func listEntries(in directory: URL) throws -> [URL]
    func identity(of url: URL) throws -> BatchRenameIdentity
    func isCaseSensitive(at directory: URL) -> Bool
    func renameExclusively(_ source: URL, to destination: URL) throws
}

public struct LocalBatchRenameFileSystem: BatchRenameFileSystem {
    public init() {}

    public func listEntries(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [])
    }

    public func identity(of url: URL) throws -> BatchRenameIdentity {
        var info = stat()
        let result = url.withUnsafeFileSystemRepresentation { path in path.map { Darwin.lstat($0, &info) } ?? -1 }
        guard result == 0 else { throw BatchRenameFileSystemError(code: errno, path: url.path) }
        return BatchRenameIdentity(device: UInt64(info.st_dev), inode: UInt64(info.st_ino))
    }

    public func isCaseSensitive(at directory: URL) -> Bool {
        let path = directory.resolvingSymlinksInPath().standardizedFileURL
        let value = path.withUnsafeFileSystemRepresentation { representation in
            representation.map { Darwin.pathconf($0, _PC_CASE_SENSITIVE) } ?? -1
        }
        return value > 0
    }

    public func renameExclusively(_ source: URL, to destination: URL) throws {
        let result = source.withUnsafeFileSystemRepresentation { sourcePath -> Int32 in
            guard let sourcePath else { return -1 }
            return destination.withUnsafeFileSystemRepresentation { destinationPath in
                guard let destinationPath else { return -1 }
                return Darwin.renamex_np(sourcePath, destinationPath, UInt32(RENAME_EXCL))
            }
        }
        guard result == 0 else { throw BatchRenameFileSystemError(code: errno, path: destination.path) }
    }
}

public enum BatchRenamePhase: String, Sendable {
    case validating
    case staging
    case committing
    case rollingBack
}

public struct BatchRenameProgress: Sendable {
    public let phase: BatchRenamePhase
    public let completedItems: Int
    public let totalItems: Int
    public let currentURL: URL?

    public init(phase: BatchRenamePhase, completedItems: Int, totalItems: Int, currentURL: URL?) {
        self.phase = phase
        self.completedItems = completedItems
        self.totalItems = totalItems
        self.currentURL = currentURL
    }
}
public struct BatchRenameReport: Sendable, Equatable {
    public let items: [FileOperationItemResult]
    public let validationIssues: [BatchRenameIssue]
    public let wasCancelled: Bool

    public init(items: [FileOperationItemResult], validationIssues: [BatchRenameIssue], wasCancelled: Bool) {
        self.items = items
        self.validationIssues = validationIssues
        self.wasCancelled = wasCancelled
    }
}

public struct BatchRenameExecutor: Sendable {
    private let fileSystem: any BatchRenameFileSystem

    private let searchSources: SearchSourcePins

    public init(fileSystem: any BatchRenameFileSystem = LocalBatchRenameFileSystem(), searchSources: SearchSourcePins = [:]) {
        self.fileSystem = fileSystem
        self.searchSources = searchSources
    }

    /// Keep the checked parent open for every rename, including compensation.
    private func rename(_ source: URL, to destination: URL, original: URL) throws {
        guard let listed = searchSources[original.path] else {
            return try fileSystem.renameExclusively(source, to: destination)
        }
        let parent = Darwin.open(source.deletingLastPathComponent().path, O_EXEC | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw BatchRenameSourceChanged(url: original) }
        defer { _ = Darwin.close(parent) }
        try listed.require(source, in: parent)
        guard Darwin.renameatx_np(parent, source.lastPathComponent, parent, destination.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
            throw BatchRenameFileSystemError(code: errno, path: destination.path)
        }
    }

    public func validate(_ plan: BatchRenamePlan) -> [BatchRenameIssue] {
        var issues = plan.issues
        guard !plan.pairs.isEmpty else {
            if issues.isEmpty { issues.append(BatchRenameIssue(kind: .emptySelection, pairIndices: [], message: String(localized: "There are no rename pairs to apply.", bundle: .main, comment: "Batch rename error."))) }
            return issues
        }

        let sourceURLs = plan.pairs.map(\.source)
        var seen = Set<URL>()
        for i in sourceURLs.indices {
            if !seen.insert(sourceURLs[i]).inserted {
                issues.append(BatchRenameIssue(kind: .duplicateSource, pairIndices: [i], message: String(localized: "The same source item appears more than once in the selection.", bundle: .main, comment: "Batch rename error.")))
            }
        }
        for (index, pair) in plan.pairs.enumerated() where !BatchRenamePlanner.isValidName(pair.newName) {
            issues.append(BatchRenameIssue(kind: .invalidName, pairIndices: [index], message: String(localized: "‘\(pair.newName)’ is not a valid single filename component.", bundle: .main, comment: "Batch rename error.")))
        }

        // Every pair stays in its own directory. Validate all directories before
        // staging anything, retaining the original preview indices and rollback order.
        let groups = Dictionary(grouping: plan.pairs.indices) { sourceURLs[$0].deletingLastPathComponent().standardizedFileURL }
        if plan.pairs.contains(where: {
            $0.source.deletingLastPathComponent().standardizedFileURL != $0.destination.deletingLastPathComponent().standardizedFileURL
        }) || (groups.count > 1 && LocalSelectionConflict.containsNestedItems(sourceURLs)) {
            issues.append(BatchRenameIssue(kind: .differentDirectory, pairIndices: Array(plan.pairs.indices), message: String(localized: "Keep each item in its own folder and select folders separately from their contents.", bundle: .main, comment: "Batch rename error.")))
            return uniqueIssues(issues)
        }

        for (parent, indices) in groups {
            let caseSensitive = fileSystem.isCaseSensitive(at: parent)
            for i in indices {
                let name = plan.pairs[i].newName
                let duplicates = indices.filter { $0 < i && namesEqual(name, plan.pairs[$0].newName, caseSensitive: caseSensitive) }
                if !duplicates.isEmpty {
                    issues.append(BatchRenameIssue(kind: .duplicateTarget, pairIndices: duplicates + [i], message: String(localized: "Two selected items would have the same target name on this volume.", bundle: .main, comment: "Batch rename error.")))
                }
            }

            let entries: [URL]
            do { entries = try fileSystem.listEntries(in: parent) }
            catch {
                issues.append(BatchRenameIssue(kind: .unreadableDirectory, pairIndices: indices, message: String(localized: "Could not inspect the target directory: \(error.localizedDescription)", bundle: .main, comment: "Batch rename error.")))
                continue
            }

            for index in indices {
                let pair = plan.pairs[index]
                do {
                    try searchSources[pair.source.path]?.require(pair.source)
                    _ = try fileSystem.identity(of: pair.source)
                }
                catch {
                    issues.append(BatchRenameIssue(kind: .missingSource, pairIndices: [index], message: String(localized: "The selected source is unavailable: \(error.localizedDescription)", bundle: .main, comment: "Batch rename error.")))
                }
            }

            for index in indices {
                let pair = plan.pairs[index]
                for entry in entries where namesEqual(entry.lastPathComponent, pair.newName, caseSensitive: caseSensitive) {
                    let selectedEntry = indices.contains { i in
                        namesEqual(entry.lastPathComponent, sourceURLs[i].lastPathComponent, caseSensitive: caseSensitive)
                    }
                    if !selectedEntry {
                        issues.append(BatchRenameIssue(kind: .existingDestination, pairIndices: [index], message: String(localized: "A target named ‘\(pair.newName)’ already exists outside the selection.", bundle: .main, comment: "Batch rename error.")))
                        break
                    }
                }
            }
        }
        return uniqueIssues(issues)
    }

    public func execute(
        _ plan: BatchRenamePlan,
        progress: @escaping @Sendable (BatchRenameProgress) -> Void = { _ in }
    ) -> BatchRenameReport {
        let total = plan.pairs.count
        progress(BatchRenameProgress(phase: .validating, completedItems: 0, totalItems: total, currentURL: nil))
        if Task.isCancelled { return cancelledReport(plan) }
        let issues = validate(plan)
        if Task.isCancelled { return cancelledReport(plan) }
        guard issues.isEmpty else {
            return BatchRenameReport(
                items: plan.pairs.map { FileOperationItemResult(source: $0.source, destination: $0.destination, outcome: .failed(String(localized: "Validation failed; no items were changed.", bundle: .main, comment: "Batch rename error."))) },
                validationIssues: issues,
                wasCancelled: false
            )
        }

        let changedIndices = plan.pairs.indices.filter { plan.pairs[$0].source.path != plan.pairs[$0].destination.path }
        guard !changedIndices.isEmpty else {
            return BatchRenameReport(items: plan.pairs.map { FileOperationItemResult(source: $0.source, destination: $0.destination, outcome: .completed) }, validationIssues: [], wasCancelled: false)
        }

        var stagingURLs: [Int: URL] = [:]
        var stagedIndices: [Int] = []
        var committedIndices: [Int] = []
        var failedIndex: Int?
        var activeIndex: Int?
        var failure: Error = BatchRenameFileSystemError(code: EIO, path: plan.pairs[changedIndices[0]].source.path)
        var failurePhase: BatchRenamePhase = .staging

        do {
            failurePhase = .staging
            for (completed, index) in changedIndices.enumerated() {
                activeIndex = index
                try Task.checkCancellation()
                progress(BatchRenameProgress(phase: .staging, completedItems: completed, totalItems: changedIndices.count, currentURL: plan.pairs[index].source))
                try Task.checkCancellation()
                let pair = plan.pairs[index]
                let identity = try fileSystem.identity(of: pair.source)
                let temporary = pair.source.deletingLastPathComponent().appendingPathComponent(".wscommander-batch-rename-\(UUID().uuidString)-\(index)")
                try Task.checkCancellation()
                try rename(pair.source, to: temporary, original: pair.source)
                stagingURLs[index] = temporary
                stagedIndices.append(index)
                guard try fileSystem.identity(of: temporary) == identity else {
                    throw BatchRenameSourceChanged(url: pair.source)
                }
                activeIndex = nil
            }
            failurePhase = .committing
            for (completed, index) in changedIndices.enumerated() {
                try Task.checkCancellation()
                activeIndex = index
                progress(BatchRenameProgress(phase: .committing, completedItems: completed, totalItems: changedIndices.count, currentURL: plan.pairs[index].destination))
                try Task.checkCancellation()
                guard let temporary = stagingURLs[index] else { throw BatchRenameInternalError.missingStagingURL }
                try Task.checkCancellation()
                try rename(temporary, to: plan.pairs[index].destination, original: plan.pairs[index].source)
                stagingURLs[index] = nil
                committedIndices.append(index)
                activeIndex = nil
            }
            progress(BatchRenameProgress(phase: .committing, completedItems: changedIndices.count, totalItems: changedIndices.count, currentURL: nil))
            return BatchRenameReport(items: plan.pairs.map { FileOperationItemResult(source: $0.source, destination: $0.destination, outcome: .completed) }, validationIssues: [], wasCancelled: false)
        } catch {
            failure = error
            failedIndex = activeIndex
        }

        let wasCancelled = failure is CancellationError || Task.isCancelled
        progress(BatchRenameProgress(phase: .rollingBack, completedItems: 0, totalItems: changedIndices.count, currentURL: nil))
        var partialLocations: [Int: URL] = [:]
        for index in committedIndices.reversed() {
            let temporary = stagingURLs[index] ?? stagingURL(for: plan.pairs[index], index: index)
            do {
                try rename(plan.pairs[index].destination, to: temporary, original: plan.pairs[index].source)
                stagingURLs[index] = temporary
            } catch {
                partialLocations[index] = plan.pairs[index].destination
            }
        }
        for index in stagedIndices.reversed() {
            guard partialLocations[index] == nil, let temporary = stagingURLs[index] else { continue }
            do {
                try rename(temporary, to: plan.pairs[index].source, original: plan.pairs[index].source)
                stagingURLs[index] = nil
            } catch {
                partialLocations[index] = temporary
            }
        }

        let results = plan.pairs.enumerated().map { index, pair -> FileOperationItemResult in
            if plan.pairs[index].source.path == plan.pairs[index].destination.path {
                return FileOperationItemResult(source: pair.source, destination: pair.destination, outcome: .completed)
            }
            if let location = partialLocations[index] {
                return FileOperationItemResult(source: pair.source, destination: location, outcome: .partialOutput(location, wasCancelled ? String(localized: "Batch rename was cancelled and rollback could not restore the original name (\(failure.localizedDescription)).", bundle: .main, comment: "Batch rename error.") : String(localized: "Batch rename failed and rollback could not restore the original name (\(failure.localizedDescription)).", bundle: .main, comment: "Batch rename error.")))
            }
            if wasCancelled {
                return FileOperationItemResult(source: pair.source, destination: pair.destination, outcome: .cancelled)
            }
            let detail = index == failedIndex ? failure.localizedDescription : String(localized: "Batch rename was stopped during \(failurePhase.rawValue); the original name was restored or left unchanged.", bundle: .main, comment: "Batch rename error.")
            return FileOperationItemResult(source: pair.source, destination: pair.destination, outcome: .failed(detail))
        }
        return BatchRenameReport(items: results, validationIssues: [], wasCancelled: wasCancelled)
    }

    private func cancelledReport(_ plan: BatchRenamePlan) -> BatchRenameReport {
        BatchRenameReport(
            items: plan.pairs.map { FileOperationItemResult(source: $0.source, destination: $0.destination, outcome: .cancelled) },
            validationIssues: [],
            wasCancelled: true
        )
    }

    private func stagingURL(for pair: BatchRenamePair, index: Int) -> URL {
        pair.source.deletingLastPathComponent().appendingPathComponent(".wscommander-batch-rollback-\(UUID().uuidString)-\(index)")
    }

    private func namesEqual(_ lhs: String, _ rhs: String, caseSensitive: Bool) -> Bool {
        if caseSensitive { return lhs.utf8.elementsEqual(rhs.utf8) }
        return lhs.compare(rhs, options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX")) == .orderedSame
    }

    private func uniqueIssues(_ issues: [BatchRenameIssue]) -> [BatchRenameIssue] {
        var seen = Set<BatchRenameIssue>()
        return issues.filter { seen.insert($0).inserted }
    }
}

private struct BatchRenameFileSystemError: LocalizedError {
    let code: Int32
    let path: String
    var errorDescription: String? { "\(String(cString: strerror(code))) (\(path))" }
}

private struct BatchRenameSourceChanged: LocalizedError {
    let url: URL
    var errorDescription: String? { String(localized: "The selected source changed during batch rename: \(url.path)", bundle: .main, comment: "Batch rename error.") }
}

private enum BatchRenameInternalError: Error {
    case missingStagingURL
}
public struct BatchRenamePreset: Codable, Equatable, Sendable {
    public let name: String
    public let rules: BatchRenameRules
    public init(name: String, rules: BatchRenameRules) { self.name = name; self.rules = rules }
}

public struct BatchRenamePresetStore: Sendable {
    public let fileURL: URL
    public init(fileURL: URL) { self.fileURL = fileURL }
    public func load() throws -> [BatchRenamePreset] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: fileURL))
        guard document.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return document.presets
    }
    public func save(_ preset: BatchRenamePreset) throws {
        var presets = try load()
        if let index = presets.firstIndex(where: { $0.name == preset.name }) { presets[index] = preset }
        else { presets.append(preset) }
        try persist(presets)
    }
    public func delete(named name: String) throws { try persist(load().filter { $0.name != name }) }
    private func persist(_ presets: [BatchRenamePreset]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(Document(version: 1, presets: presets)).write(to: fileURL, options: .atomic)
    }
    private struct Document: Codable { let version: Int; let presets: [BatchRenamePreset] }
}
public struct BatchRenameSettingsStore: Sendable {
    public let fileURL: URL
    public init(fileURL: URL) { self.fileURL = fileURL }
    public func load() throws -> BatchRenameRules? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: fileURL))
        guard document.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return document.rules
    }
    public func save(_ rules: BatchRenameRules) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(Document(version: 1, rules: rules)).write(to: fileURL, options: .atomic)
    }
    private struct Document: Codable { let version: Int; let rules: BatchRenameRules }
}
