import Foundation

/// A JSON value used for automation API parameters, results, and schemas.
public enum JSONValue: Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    /// Parses one JSON document; returns nil when the bytes are not valid JSON.
    public static func parse(_ data: Data) -> JSONValue? {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return JSONValue(foundation: object)
    }

    init?(foundation value: Any) {
        switch value {
        case is NSNull:
            self = .null
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                let double = number.doubleValue
                // Whole doubles such as 3.0 stay usable where an integer is expected.
                if double.rounded() == double, abs(double) < 9_007_199_254_740_992 { self = .int(Int64(double)) }
                else { self = .double(double) }
            } else {
                self = .int(number.int64Value)
            }
        case let string as String:
            self = .string(string)
        case let array as [Any]:
            var values: [JSONValue] = []
            values.reserveCapacity(array.count)
            for element in array {
                guard let converted = JSONValue(foundation: element) else { return nil }
                values.append(converted)
            }
            self = .array(values)
        case let dictionary as [String: Any]:
            var values: [String: JSONValue] = [:]
            for (key, element) in dictionary {
                guard let converted = JSONValue(foundation: element) else { return nil }
                values[key] = converted
            }
            self = .object(values)
        default:
            return nil
        }
    }

    var foundation: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let value): return value
        case .int(let value): return value
        case .double(let value): return value.isFinite ? value : 0
        case .string(let value): return value
        case .array(let values): return values.map(\.foundation)
        case .object(let values): return values.mapValues(\.foundation)
        }
    }

    /// One line of JSON with sorted object keys and no raw newlines.
    public var serialized: Data {
        let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
        return (try? JSONSerialization.data(withJSONObject: foundation, options: options)) ?? Data("null".utf8)
    }

    public var serializedString: String { String(decoding: serialized, as: UTF8.self) }

    public subscript(key: String) -> JSONValue? {
        if case .object(let values) = self { return values[key] }
        return nil
    }

    public var stringValue: String? { if case .string(let value) = self { return value }; return nil }
    public var boolValue: Bool? { if case .bool(let value) = self { return value }; return nil }
    public var intValue: Int? {
        if case .int(let value) = self { return Int(exactly: value) }
        return nil
    }
    public var doubleValue: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .double(let value): return value
        default: return nil
        }
    }
    public var arrayValue: [JSONValue]? { if case .array(let values) = self { return values }; return nil }
    public var objectValue: [String: JSONValue]? { if case .object(let values) = self { return values }; return nil }
    public var isNull: Bool { self == .null }

    /// Builds an object, leaving out keys whose value is nil.
    public static func compact(_ pairs: KeyValuePairs<String, JSONValue?>) -> JSONValue {
        var values: [String: JSONValue] = [:]
        for (key, value) in pairs { if let value { values[key] = value } }
        return .object(values)
    }

    public static func date(_ date: Date) -> JSONValue {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return .string(formatter.string(from: date))
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
                     ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral,
                     ExpressibleByNilLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int64) { self = .int(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
    public init(nilLiteral: ()) { self = .null }
}

/// Validates a value against the JSON Schema subset the automation API uses:
/// `type`, `properties`, `required`, `additionalProperties: false`, `enum`, `items`,
/// `minimum`, `maximum`, `minItems`, `maxItems`, `minLength`, and `maxLength`.
public enum AutomationSchemaValidator {
    public struct Failure: Error, Equatable, Sendable {
        public let path: String
        public let message: String
    }

    public static func validate(_ value: JSONValue, against schema: JSONValue, path: String = "params") throws {
        if let allowed = schema["enum"]?.arrayValue, !allowed.contains(value) {
            let names = allowed.map(\.serializedString).joined(separator: ", ")
            throw Failure(path: path, message: "must be one of \(names)")
        }
        guard let type = schema["type"]?.stringValue else { return }
        switch type {
        case "object":
            guard case .object(let members) = value else { throw Failure(path: path, message: "must be an object") }
            let properties = schema["properties"]?.objectValue ?? [:]
            for name in schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? [] where members[name] == nil {
                throw Failure(path: "\(path).\(name)", message: "is required")
            }
            for key in members.keys.sorted() {
                guard let property = properties[key] else {
                    if schema["additionalProperties"] == .bool(false) {
                        throw Failure(path: "\(path).\(key)", message: "is not a known parameter")
                    }
                    continue
                }
                try validate(members[key]!, against: property, path: "\(path).\(key)")
            }
        case "array":
            guard case .array(let elements) = value else { throw Failure(path: path, message: "must be an array") }
            if let minimum = schema["minItems"]?.intValue, elements.count < minimum {
                throw Failure(path: path, message: "must contain at least \(minimum) item(s)")
            }
            if let maximum = schema["maxItems"]?.intValue, elements.count > maximum {
                throw Failure(path: path, message: "must contain at most \(maximum) item(s)")
            }
            if let items = schema["items"] {
                for (index, element) in elements.enumerated() {
                    try validate(element, against: items, path: "\(path)[\(index)]")
                }
            }
        case "string":
            guard case .string(let string) = value else { throw Failure(path: path, message: "must be a string") }
            if let minimum = schema["minLength"]?.intValue, string.utf8.count < minimum {
                throw Failure(path: path, message: minimum == 1 ? "must not be empty" : "must be at least \(minimum) bytes")
            }
            if let maximum = schema["maxLength"]?.intValue, string.utf8.count > maximum {
                throw Failure(path: path, message: "must be at most \(maximum) bytes")
            }
        case "integer":
            guard case .int(let integer) = value else { throw Failure(path: path, message: "must be an integer") }
            if let minimum = schema["minimum"]?.doubleValue, Double(integer) < minimum {
                throw Failure(path: path, message: "must be at least \(Int64(minimum))")
            }
            if let maximum = schema["maximum"]?.doubleValue, Double(integer) > maximum {
                throw Failure(path: path, message: "must be at most \(Int64(maximum))")
            }
        case "number":
            guard let number = value.doubleValue else { throw Failure(path: path, message: "must be a number") }
            if let minimum = schema["minimum"]?.doubleValue, number < minimum {
                throw Failure(path: path, message: "must be at least \(minimum)")
            }
            if let maximum = schema["maximum"]?.doubleValue, number > maximum {
                throw Failure(path: path, message: "must be at most \(maximum)")
            }
        case "boolean":
            guard case .bool = value else { throw Failure(path: path, message: "must be true or false") }
        default:
            throw Failure(path: path, message: "uses an unsupported schema type \(type)")
        }
    }
}
