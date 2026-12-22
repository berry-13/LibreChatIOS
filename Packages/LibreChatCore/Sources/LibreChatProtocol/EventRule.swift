import Foundation

public struct EventConditions: Decodable, Sendable {
    public let match: String
    public let rules: [EventRule]
}

public struct EventRule: Decodable, Identifiable, Sendable {
    public let id = UUID()
    public var field, op: String
    public var text: String
    // A list entry can itself contain a newline. Reuse its wire representation
    // when the user edits another rule or only changes the match mode.
    private var original: (field: String, op: String, text: String, value: JSONValue?)?

    public init(field: String) {
        self.field = field
        op = "exists"
        text = ""
    }

    private enum Keys: CodingKey { case field, op, value }
    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: Keys.self)
        field = try data.decode(String.self, forKey: .field)
        op = try data.decode(String.self, forKey: .op)
        let value = try data.decodeIfPresent(JSONValue.self, forKey: .value)
        switch value {
        case .array(let values): text = values.compactMap(\.stringValue).joined(separator: "\n")
        case .string(let value): text = value
        case .number(let value): text = String(value)
        case .bool(let value): text = String(value)
        default: text = ""
        }
        original = (field, op, text, value)
    }

    public static func label(_ name: String) -> String {
        name.replacingOccurrences(of: "github.", with: "GitHub ")
            .replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
            .capitalized.replacingOccurrences(of: "Github", with: "GitHub")
    }

    public static func fields(_ events: [String]) -> [String] {
        var names = Set<String>()
        for event in events {
            if event == "webhook.received" { names.formUnion(["type", "body", "bytes"]) }
            if event.hasPrefix("linear.") {
                names.formUnion(["identifier", "url", "actor", "state", "title", "labels", "team", "body"])
            }
            if event.hasPrefix("github.") {
                names.formUnion(["repo", "number", "actor", "bot", "url", "title", "labels"])
                if event.contains("pull_request_review") || event == "github.check_suite.completed" {
                    names.formUnion(["base", "sha"])
                }
                switch event {
                case "github.check_suite.completed": names.insert("check.conclusion")
                case "github.pull_request.closed": names.formUnion(["base", "outcome"])
                default:
                    names.formUnion(["body", "actor.association"])
                    if event == "github.pull_request_review.submitted" { names.insert("review.state") }
                }
            }
        }
        return names.sorted()
    }

    public var operations: [String] {
        let basic = ["exists", "missing"]
        let equality = ["is", "is_not", "in", "not_in"]
        let contains = ["contains", "not_contains", "like"]
        switch field {
        case "number", "bytes": return basic + ["is", "is_not", "gt", "lt"]
        case "bot": return basic + ["is"]
        case "labels": return basic + contains
        case "review.state", "actor.association", "outcome", "check.conclusion": return basic + equality
        default: return basic + equality + contains
        }
    }

    public var needsValue: Bool { op != "exists" && op != "missing" }
    public var many: Bool { op == "in" || op == "not_in" }
    public static func lines(_ input: String) -> [String] {
        input.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    public static func valid(_ values: [String], key: String) -> Bool {
        values.count <= 50 && values.allSatisfy {
            if key == "types" {
                return $0.range(of: #"^[A-Za-z0-9][A-Za-z0-9_.:/-]{0,127}\*?$"#, options: .regularExpression) != nil
            }
            return (1...256).contains($0.utf16.count)
        }
    }

    public var encoded: JSONValue? {
        guard operations.contains(op) else { return nil }
        var result: [String: JSONValue] = ["field": .string(field), "op": .string(op)]
        if let original, original.field == field, original.op == op, original.text == text {
            result["value"] = original.value
        } else if needsValue {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if many {
                let list = Self.lines(text)
                guard !list.isEmpty, Self.valid(list, key: "") else { return nil }
                result["value"] = .array(list.map(JSONValue.string))
            } else if field == "number" || field == "bytes" {
                guard let number = Double(value), number.isFinite else { return nil }
                result["value"] = .number(number)
            } else if field == "bot" {
                guard let flag = Bool(value) else { return nil }
                result["value"] = .bool(flag)
            } else {
                guard Self.valid([value], key: "") else { return nil }
                result["value"] = .string(value)
            }
        }
        return .object(result)
    }
}
