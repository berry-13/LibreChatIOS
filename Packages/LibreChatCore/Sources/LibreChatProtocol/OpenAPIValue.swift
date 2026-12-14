import Foundation
import Yams

/// A parsed OpenAPI document value that keeps JavaScript object semantics:
/// key order, last-wins duplicates and object identity, so the action parser
/// produces the same tools as the web's `openapiToFunction`.
public enum OpenAPIValue: Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([OpenAPIValue])
    case object(OpenAPIObject)

    public var object: OpenAPIObject? {
        if case let .object(object) = self { return object }
        return nil
    }

    public var string: String? {
        if case let .string(string) = self { return string }
        return nil
    }

    public subscript(key: String) -> OpenAPIValue? {
        object?[key]
    }

    /// JavaScript truthiness.
    var isTruthy: Bool {
        switch self {
        case .null: return false
        case let .bool(value): return value
        case let .number(value): return value != 0 && !value.isNaN
        case let .string(value): return !value.isEmpty
        case .array, .object: return true
        }
    }

    /// `String(value)` in JavaScript, for keys and template literals.
    var jsString: String {
        switch self {
        case .null: return "null"
        case let .bool(value): return value ? "true" : "false"
        case let .number(value): return OpenAPIValue.jsNumber(value)
        case let .string(value): return value
        case let .array(values):
            return values.map { value in
                if case .null = value { return "" }
                return value.jsString
            }.joined(separator: ",")
        case .object: return "[object Object]"
        }
    }

    /// `typeof value === 'object'` for a defined value.
    var isJSObject: Bool {
        switch self {
        case .null, .array, .object: return true
        default: return false
        }
    }

    /// `Number.prototype.toString()`: Swift's shortest round-trip digits laid
    /// out by the ECMAScript rules for plain or exponential notation.
    static func jsNumber(_ value: Double) -> String {
        if value.isNaN { return "NaN" }
        if value.isInfinite { return value < 0 ? "-Infinity" : "Infinity" }
        if value == 0 { return "0" }
        let sign = value < 0 ? "-" : ""
        // Swift prints e.g. "123.45", "1e-05" or "1.2345e+21".
        let text = "\(abs(value))"
        let parts = text.lowercased().split(separator: "e", maxSplits: 1)
        let mantissa = String(parts[0])
        let exponent = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
        let pieces = mantissa.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let integerPart = String(pieces[0])
        let fractionPart = pieces.count > 1 ? String(pieces[1]) : ""
        var digits = integerPart + fractionPart
        var point = integerPart.count + exponent
        let leadingZeros = digits.prefix { $0 == "0" }.count
        digits.removeFirst(leadingZeros)
        point -= leadingZeros
        while digits.hasSuffix("0") { digits.removeLast() }
        if digits.isEmpty { return "0" }
        let k = digits.count
        let n = point
        if k <= n, n <= 21 {
            return sign + digits + String(repeating: "0", count: n - k)
        }
        if 0 < n, n <= 21 {
            return sign + String(digits.prefix(n)) + "." + String(digits.dropFirst(n))
        }
        if -6 < n, n <= 0 {
            return sign + "0." + String(repeating: "0", count: -n) + digits
        }
        let power = n - 1
        let head = k == 1 ? digits : String(digits.prefix(1)) + "." + String(digits.dropFirst())
        return sign + head + "e" + (power < 0 ? "-" : "+") + String(abs(power))
    }

    /// `JSON.stringify(value)`, keeping object key order.
    public var jsonText: String {
        var output = ""
        write(to: &output)
        return output
    }

    private func write(to output: inout String) {
        switch self {
        case .null:
            output += "null"
        case let .bool(value):
            output += value ? "true" : "false"
        case let .number(value):
            output += value.isFinite ? OpenAPIValue.jsNumber(value) : "null"
        case let .string(value):
            OpenAPIValue.writeString(value, to: &output)
        case let .array(values):
            output += "["
            for (offset, value) in values.enumerated() {
                if offset > 0 { output += "," }
                value.write(to: &output)
            }
            output += "]"
        case let .object(object):
            output += "{"
            for (offset, entry) in object.entries.enumerated() {
                if offset > 0 { output += "," }
                OpenAPIValue.writeString(entry.key, to: &output)
                output += ":"
                entry.value.write(to: &output)
            }
            output += "}"
        }
    }

    private static func writeString(_ value: String, to output: inout String) {
        output += "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\u{08}": output += "\\b"
            case "\u{0C}": output += "\\f"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            default:
                if scalar.value < 0x20 {
                    output += String(format: "\\u%04x", scalar.value)
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        output += "\""
    }

    /// The app's unordered JSON value as an ordered one, keys in their given order.
    public init(_ json: JSONValue) {
        switch json {
        case .null: self = .null
        case let .bool(value): self = .bool(value)
        case let .number(value): self = .number(value)
        case let .string(value): self = .string(value)
        case let .array(values): self = .array(values.map(OpenAPIValue.init))
        case let .object(object):
            self = .object(OpenAPIObject(object.keys.sorted().map { ($0, OpenAPIValue(object[$0] ?? .null)) }))
        }
    }

    /// `Object.entries(value)` for the shapes an OpenAPI document can hold.
    var jsEntries: [(key: String, value: OpenAPIValue)] {
        switch self {
        case let .object(object):
            return object.entries
        case let .array(values):
            return values.enumerated().map { (String($0.offset), $0.element) }
        case let .string(string):
            return string.utf16.indices.enumerated().map { offset, index in
                let unit = string.utf16[index]
                return (String(offset), .string(String(utf16CodeUnits: [unit], count: 1)))
            }
        default:
            return []
        }
    }

    /// Converts to the app's unordered JSON value.
    public var jsonValue: JSONValue {
        switch self {
        case .null: return .null
        case let .bool(value): return .bool(value)
        case let .number(value): return value.isFinite ? .number(value) : .null
        case let .string(value): return .string(value)
        case let .array(values): return .array(values.map(\.jsonValue))
        case let .object(object):
            return .object(Dictionary(object.entries.map { ($0.key, $0.value.jsonValue) }, uniquingKeysWith: { $1 }))
        }
    }
}

/// A property key compared by its exact code units, as JavaScript compares
/// keys. Swift's `String` equality would merge canonically equivalent keys.
struct ExactKey: Hashable, Sendable {
    let utf8: [UInt8]

    init(_ string: String) {
        utf8 = Array(string.utf8)
    }
}

/// An ordered object. A class, so `$ref` resolution yields the same instance
/// each time, matching the identity checks in the web's `allOf` handling.
public final class OpenAPIObject: Sendable, Equatable {
    /// Entries in JavaScript property order: integer-like keys ascending, then insertion order.
    public let entries: [(key: String, value: OpenAPIValue)]
    private let index: [ExactKey: Int]

    /// Builds an object as repeated assignment would: a repeated key keeps its first position and takes the last value.
    public init(_ pairs: [(String, OpenAPIValue)]) {
        var keys: [String] = []
        var values: [ExactKey: OpenAPIValue] = [:]
        for (key, value) in pairs {
            if values.updateValue(value, forKey: ExactKey(key)) == nil {
                keys.append(key)
            }
        }
        let integers = keys.filter(OpenAPIObject.isArrayIndex).sorted { (UInt32($0) ?? 0) < (UInt32($1) ?? 0) }
        let others = keys.filter { !OpenAPIObject.isArrayIndex($0) }
        let ordered = (integers + others).map { (key: $0, value: values[ExactKey($0)] ?? .null) }
        entries = ordered
        index = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { (ExactKey($0.element.key), $0.offset) })
    }

    public subscript(key: String) -> OpenAPIValue? {
        index[ExactKey(key)].map { entries[$0].value }
    }

    public var keys: [String] { entries.map(\.key) }

    func has(_ key: String) -> Bool { index[ExactKey(key)] != nil }

    /// `{ ...self, [key]: value }`.
    func setting(_ key: String, _ value: OpenAPIValue) -> OpenAPIObject {
        OpenAPIObject(entries.map { ($0.key, $0.value) } + [(key, value)])
    }

    public static func == (lhs: OpenAPIObject, rhs: OpenAPIObject) -> Bool {
        lhs === rhs || (lhs.keys == rhs.keys && zip(lhs.entries, rhs.entries).allSatisfy { $0.value == $1.value })
    }

    static func isArrayIndex(_ key: String) -> Bool {
        guard let value = UInt32(key), value != UInt32.max else { return false }
        return String(value) == key
    }
}

// MARK: - Loading

enum OpenAPILoadError: Error {
    case invalidJSON
    case invalidYAML(String)
}

extension OpenAPIValue {
    /// `JSON.parse(text)`, falling back to js-yaml's `load(text)` like the web.
    /// Returns nil where JavaScript would produce `undefined` (an empty YAML document).
    static func load(_ text: String) throws -> OpenAPIValue? {
        var parser = JSONTextParser(text)
        if let value = try? parser.parse() {
            return value
        }
        guard let node = try compose(yaml: text, YAMLSchema.resolver) else {
            return nil
        }
        var aliases: [String: OpenAPIObject] = [:]
        return try YAMLSchema.value(of: node, aliases: &aliases)
    }
}

/// A strict `JSON.parse` port that keeps key order.
private struct JSONTextParser {
    private let bytes: [UInt8]
    private var position = 0

    init(_ text: String) {
        bytes = Array(text.utf8)
    }

    mutating func parse() throws -> OpenAPIValue {
        skipWhitespace()
        let value = try parseValue(depth: 0)
        skipWhitespace()
        guard position == bytes.count else { throw OpenAPILoadError.invalidJSON }
        return value
    }

    private mutating func skipWhitespace() {
        while position < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[position]) {
            position += 1
        }
    }

    private func peek() -> UInt8? {
        position < bytes.count ? bytes[position] : nil
    }

    private mutating func expect(_ literal: String) throws {
        let utf8 = Array(literal.utf8)
        guard position + utf8.count <= bytes.count, Array(bytes[position..<position + utf8.count]) == utf8 else {
            throw OpenAPILoadError.invalidJSON
        }
        position += utf8.count
    }

    private mutating func parseValue(depth: Int) throws -> OpenAPIValue {
        guard depth < 10_000, let byte = peek() else { throw OpenAPILoadError.invalidJSON }
        switch byte {
        case UInt8(ascii: "{"):
            position += 1
            var pairs: [(String, OpenAPIValue)] = []
            skipWhitespace()
            if peek() == UInt8(ascii: "}") {
                position += 1
                return .object(OpenAPIObject(pairs))
            }
            while true {
                skipWhitespace()
                guard peek() == UInt8(ascii: "\"") else { throw OpenAPILoadError.invalidJSON }
                let key = try parseString()
                skipWhitespace()
                try expect(":")
                skipWhitespace()
                pairs.append((key, try parseValue(depth: depth + 1)))
                skipWhitespace()
                if peek() == UInt8(ascii: ",") {
                    position += 1
                    continue
                }
                try expect("}")
                return .object(OpenAPIObject(pairs))
            }
        case UInt8(ascii: "["):
            position += 1
            var values: [OpenAPIValue] = []
            skipWhitespace()
            if peek() == UInt8(ascii: "]") {
                position += 1
                return .array(values)
            }
            while true {
                skipWhitespace()
                values.append(try parseValue(depth: depth + 1))
                skipWhitespace()
                if peek() == UInt8(ascii: ",") {
                    position += 1
                    continue
                }
                try expect("]")
                return .array(values)
            }
        case UInt8(ascii: "\""):
            return .string(try parseString())
        case UInt8(ascii: "t"):
            try expect("true")
            return .bool(true)
        case UInt8(ascii: "f"):
            try expect("false")
            return .bool(false)
        case UInt8(ascii: "n"):
            try expect("null")
            return .null
        default:
            return .number(try parseNumber())
        }
    }

    private mutating func parseNumber() throws -> Double {
        let start = position
        if peek() == UInt8(ascii: "-") { position += 1 }
        guard let first = peek(), isDigit(first) else { throw OpenAPILoadError.invalidJSON }
        position += 1
        if first != UInt8(ascii: "0") {
            while let byte = peek(), isDigit(byte) { position += 1 }
        }
        if peek() == UInt8(ascii: ".") {
            position += 1
            guard let byte = peek(), isDigit(byte) else { throw OpenAPILoadError.invalidJSON }
            while let byte = peek(), isDigit(byte) { position += 1 }
        }
        if peek() == UInt8(ascii: "e") || peek() == UInt8(ascii: "E") {
            position += 1
            if peek() == UInt8(ascii: "+") || peek() == UInt8(ascii: "-") { position += 1 }
            guard let byte = peek(), isDigit(byte) else { throw OpenAPILoadError.invalidJSON }
            while let byte = peek(), isDigit(byte) { position += 1 }
        }
        let text = String(decoding: bytes[start..<position], as: UTF8.self)
        guard let value = Double(text) else { throw OpenAPILoadError.invalidJSON }
        return value
    }

    private func isDigit(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
    }

    private mutating func parseString() throws -> String {
        position += 1
        var units: [UInt16] = []
        var raw: [UInt8] = []
        func flush() {
            units.append(contentsOf: String(decoding: raw, as: UTF8.self).utf16)
            raw.removeAll()
        }
        while true {
            guard let byte = peek() else { throw OpenAPILoadError.invalidJSON }
            position += 1
            switch byte {
            case UInt8(ascii: "\""):
                flush()
                return String(decoding: units, as: UTF16.self)
            case UInt8(ascii: "\\"):
                flush()
                guard let escape = peek() else { throw OpenAPILoadError.invalidJSON }
                position += 1
                switch escape {
                case UInt8(ascii: "\""): units.append(0x22)
                case UInt8(ascii: "\\"): units.append(0x5C)
                case UInt8(ascii: "/"): units.append(0x2F)
                case UInt8(ascii: "b"): units.append(0x08)
                case UInt8(ascii: "f"): units.append(0x0C)
                case UInt8(ascii: "n"): units.append(0x0A)
                case UInt8(ascii: "r"): units.append(0x0D)
                case UInt8(ascii: "t"): units.append(0x09)
                case UInt8(ascii: "u"):
                    guard position + 4 <= bytes.count,
                          let unit = UInt16(String(decoding: bytes[position..<position + 4], as: UTF8.self), radix: 16)
                    else { throw OpenAPILoadError.invalidJSON }
                    position += 4
                    units.append(unit)
                default:
                    throw OpenAPILoadError.invalidJSON
                }
            default:
                guard byte >= 0x20 else { throw OpenAPILoadError.invalidJSON }
                raw.append(byte)
            }
        }
    }
}

/// js-yaml 4's default schema (core types, timestamps and merge keys) over Yams nodes.
private enum YAMLSchema {
    nonisolated(unsafe) static let resolver: Resolver = {
        // Patterns and order follow js-yaml's implicit types: null, bool, int, float, timestamp, merge.
        let rules: [(Tag.Name, String)] = [
            (.null, "^(?:~|null|Null|NULL|)$"),
            (.bool, "^(?:true|True|TRUE|false|False|FALSE)$"),
            (.int, "^[-+]?(?:0|[1-9](?:[0-9_]*[0-9])?|0[0-9](?:[0-9_]*[0-9])?|0b[01_]*[01]|0o[0-7_]*[0-7]|0x[0-9a-fA-F_]*[0-9a-fA-F])$"),
            (.float, "^(?!.*_$)(?:[-+]?(?:[0-9][0-9_]*)(?:\\.[0-9_]*)?(?:[eE][-+]?[0-9]+)?|\\.[0-9_]+(?:[eE][-+]?[0-9]+)?|[-+]?\\.(?:inf|Inf|INF)|\\.(?:nan|NaN|NAN))$"),
            (.timestamp, "^(?:[0-9]{4}-[0-9]{2}-[0-9]{2}|[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}(?:[Tt]|[ \\t]+)[0-9]{1,2}:[0-9]{2}:[0-9]{2}(?:\\.[0-9]*)?(?:[ \\t]*(?:Z|[-+][0-9]{1,2}(?::[0-9]{2})?))?)$"),
            (.merge, "^<<$"),
        ]
        var resolver = Resolver.basic
        for (tag, pattern) in rules {
            // The patterns are constants, so this cannot fail.
            if let rule = try? Resolver.Rule(tag, pattern) {
                resolver = resolver.appending(rule)
            }
        }
        return resolver
    }()

    static func tagName(_ node: Node) -> Tag.Name {
        Tag.Name(rawValue: node.tag.description)
    }

    /// `aliases` holds each converted mapping by its source position: an alias
    /// composes to its anchor's node, so it yields the same object, as in js-yaml.
    static func value(of node: Node, depth: Int = 0, aliases: inout [String: OpenAPIObject]) throws -> OpenAPIValue {
        guard depth < 10_000 else { throw OpenAPILoadError.invalidYAML("nesting") }
        switch node {
        case let .scalar(scalar):
            return try value(of: scalar, tag: tagName(node))
        case let .sequence(sequence):
            guard tagName(node) == .seq else { throw OpenAPILoadError.invalidYAML("unknown tag") }
            var values: [OpenAPIValue] = []
            for item in sequence {
                values.append(try value(of: item, depth: depth + 1, aliases: &aliases))
            }
            return .array(values)
        case let .mapping(mapping):
            guard tagName(node) == .map else { throw OpenAPILoadError.invalidYAML("unknown tag") }
            let position = node.mark.map { "\($0.line):\($0.column)" }
            if let position, let object = aliases[position] {
                return .object(object)
            }
            var pairs: [(String, OpenAPIValue)] = []
            var explicit = Set<ExactKey>()
            var merged = Set<ExactKey>()
            func store(_ key: String, _ value: OpenAPIValue) throws {
                if explicit.contains(ExactKey(key)) {
                    throw OpenAPILoadError.invalidYAML("duplicated mapping key")
                }
                explicit.insert(ExactKey(key))
                merged.remove(ExactKey(key))
                pairs.append((key, value))
            }
            func merge(_ source: OpenAPIValue) throws {
                guard case let .object(object) = source else {
                    throw OpenAPILoadError.invalidYAML("cannot merge mappings")
                }
                for (key, value) in object.entries where !explicit.contains(ExactKey(key)) && !merged.contains(ExactKey(key)) {
                    merged.insert(ExactKey(key))
                    pairs.append((key, value))
                }
            }
            for (keyNode, valueNode) in mapping {
                if case .scalar = keyNode, tagName(keyNode) == .merge {
                    let source = try value(of: valueNode, depth: depth + 1, aliases: &aliases)
                    if case let .array(sources) = source {
                        for item in sources { try merge(item) }
                    } else {
                        try merge(source)
                    }
                    continue
                }
                guard case .scalar = keyNode else {
                    throw OpenAPILoadError.invalidYAML("complex mapping key")
                }
                let key = try value(of: keyNode, depth: depth + 1, aliases: &aliases).jsString
                try store(key, try value(of: valueNode, depth: depth + 1, aliases: &aliases))
            }
            let object = OpenAPIObject(pairs)
            if let position { aliases[position] = object }
            return .object(object)
        }
    }

    private static func value(of scalar: Node.Scalar, tag: Tag.Name) throws -> OpenAPIValue {
        let text = scalar.string
        switch tag {
        case .str:
            return .string(text)
        case .null:
            return .null
        case .bool:
            switch text {
            case "true", "True", "TRUE": return .bool(true)
            case "false", "False", "FALSE": return .bool(false)
            default: throw OpenAPILoadError.invalidYAML("bool")
            }
        case .int:
            guard let number = integer(text) else { throw OpenAPILoadError.invalidYAML("int") }
            return .number(number)
        case .float:
            guard let number = float(text) else { throw OpenAPILoadError.invalidYAML("float") }
            return .number(number)
        case .timestamp:
            guard let iso = timestamp(text) else { throw OpenAPILoadError.invalidYAML("timestamp") }
            return .string(iso)
        default:
            throw OpenAPILoadError.invalidYAML("unknown tag")
        }
    }

    private static func integer(_ text: String) -> Double? {
        var value = text.replacingOccurrences(of: "_", with: "")
        var sign = 1.0
        if value.hasPrefix("-") || value.hasPrefix("+") {
            if value.hasPrefix("-") { sign = -1 }
            value.removeFirst()
        }
        if value == "0" { return sign * 0 }
        let radix: Int
        if value.hasPrefix("0b") { radix = 2 } else if value.hasPrefix("0x") { radix = 16 } else if value.hasPrefix("0o") { radix = 8 } else { radix = 10 }
        // One correctly rounded conversion, like js-yaml's parseInt(value, 10).
        if radix == 10 {
            return Double(value).map { sign * $0 }
        }
        value.removeFirst(2)
        var result = 0.0
        for character in value {
            guard let digit = character.hexDigitValue, digit < radix else { return nil }
            result = result * Double(radix) + Double(digit)
        }
        return sign * result
    }

    private static func float(_ text: String) -> Double? {
        var value = text.replacingOccurrences(of: "_", with: "").lowercased()
        let sign: Double = value.hasPrefix("-") ? -1 : 1
        if value.hasPrefix("-") || value.hasPrefix("+") { value.removeFirst() }
        if value == ".inf" { return sign * .infinity }
        if value == ".nan" { return .nan }
        if value.hasPrefix(".") { value = "0" + value }
        if value.hasSuffix(".") { value += "0" }
        value = value.replacingOccurrences(of: ".e", with: ".0e")
        return Double(value).map { sign * $0 }
    }

    /// js-yaml constructs a `Date`; `JSON.stringify` then emits `toISOString()`.
    private static func timestamp(_ text: String) -> String? {
        let pattern = "^([0-9]{4})-([0-9]{1,2})-([0-9]{1,2})(?:(?:[Tt]|[ \\t]+)([0-9]{1,2}):([0-9]{2}):([0-9]{2})(?:\\.([0-9]*))?(?:[ \\t]*(Z|([-+])([0-9]{1,2})(?::([0-9]{2}))?))?)?$"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        func group(_ index: Int) -> String? {
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
        func number(_ index: Int) -> Int64 { Int64(group(index) ?? "") ?? 0 }
        var milliseconds: Int64 = 0
        if var fraction = group(7) {
            fraction = String(fraction.prefix(3))
            while fraction.count < 3 { fraction += "0" }
            milliseconds = Int64(fraction) ?? 0
        }
        var year = number(1)
        if (0...99).contains(year) { year += 1900 }
        var time = utc(year: year, month: number(2) - 1, day: number(3), hour: number(4), minute: number(5), second: number(6), millisecond: milliseconds)
        if group(9) != nil {
            var delta = (number(10) * 60 + number(11)) * 60_000
            if group(9) == "-" { delta = -delta }
            time -= delta
        }
        return iso(time)
    }

    /// `Date.UTC`, including its month and day overflow.
    private static func utc(year: Int64, month: Int64, day: Int64, hour: Int64, minute: Int64, second: Int64, millisecond: Int64) -> Int64 {
        let normalizedYear = year + Int64((Double(month) / 12).rounded(.down))
        let normalizedMonth = ((month % 12) + 12) % 12 + 1
        let days = daysFromCivil(normalizedYear, normalizedMonth, 1) + day - 1
        return (((days * 24 + hour) * 60 + minute) * 60 + second) * 1000 + millisecond
    }

    private static func daysFromCivil(_ y: Int64, _ m: Int64, _ d: Int64) -> Int64 {
        let year = m <= 2 ? y - 1 : y
        let era = (year >= 0 ? year : year - 399) / 400
        let yoe = year - era * 400
        let doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    private static func iso(_ time: Int64) -> String {
        let millisecond = ((time % 1000) + 1000) % 1000
        let seconds = (time - millisecond) / 1000
        let secondOfDay = ((seconds % 86_400) + 86_400) % 86_400
        let days = (seconds - secondOfDay) / 86_400
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        let year = yoe + era * 400 + (month <= 2 ? 1 : 0)
        return String(
            format: "%04lld-%02lld-%02lldT%02lld:%02lld:%02lld.%03lldZ",
            year, month, day, secondOfDay / 3600, secondOfDay / 60 % 60, secondOfDay % 60, millisecond
        )
    }
}
