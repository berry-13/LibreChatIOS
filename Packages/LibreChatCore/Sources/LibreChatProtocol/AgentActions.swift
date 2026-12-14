import Foundation

/// Native port of the web's agent action spec handling in
/// `packages/data-provider/src/actions.ts`: `validateAndParseOpenAPISpec`
/// and the function-signature half of `openapiToFunction`.
public enum LibreChatAgentActions {
    public struct Validation: Sendable {
        public let status: Bool
        public let message: String
        public let spec: OpenAPIValue?
        public let serverURL: String?
    }

    /// One row of the web's "Available actions" table.
    public struct ActionOperation: Sendable, Equatable, Identifiable {
        public let name: String
        public let method: String
        public let path: String
        public let domain: String
        public var id: String { name }
    }

    public struct Functions: Sendable {
        /// `FunctionSignature.toObjectTool()` for every operation, in spec order.
        public let tools: [OpenAPIValue]
        /// The request builders keyed by operation id, in JavaScript key order.
        public let operations: [ActionOperation]
    }

    public enum ParseError: Error, Equatable {
        /// Where the JavaScript throws a TypeError on a malformed document.
        case malformed
        case unresolvedReference(String)
        case limit(String)
    }

    static let parseFailure = "Error parsing OpenAPI spec."

    // MARK: - validateAndParseOpenAPISpec

    public static func validate(_ specString: String) -> Validation {
        func failure(_ message: String) -> Validation {
            Validation(status: false, message: message, spec: nil, serverURL: nil)
        }
        do {
            guard let parsed = try OpenAPIValue.load(specString) else { return failure(parseFailure) }
            let serversFailure = failure("Could not find a valid URL in `servers`")
            guard case let .array(servers)? = try get(parsed, "servers"), let first = servers.first else {
                return serversFailure
            }
            guard let url = try get(first, "url"), url.isTruthy else { return serversFailure }

            guard let paths = try get(parsed, "paths"), paths.isTruthy, paths.isJSObject, !paths.jsEntries.isEmpty else {
                return failure("No paths found in the OpenAPI spec.")
            }

            var components = OpenAPIValue.object(OpenAPIObject([]))
            if let container = try get(parsed, "components"), container != .null,
               let schemas = try get(container, "schemas"), schemas.isTruthy {
                components = schemas
            }

            var messages: [String] = []
            for (path, methods) in paths.jsEntries {
                guard methods != .null else { throw ParseError.malformed }
                for (httpMethod, operation) in methods.jsEntries {
                    guard let responses = try get(operation, "responses"), operation.isJSObject, responses.isTruthy else {
                        continue
                    }
                    for (statusCode, response) in responses.jsEntries {
                        guard let content = try get(response, "content"), content.isTruthy,
                              let json = try get(content, "application/json"), json.isTruthy,
                              let schema = try get(json, "schema"), schema.isTruthy
                        else { continue }
                        guard schema.isJSObject else { throw ParseError.malformed }
                        guard case let .string(ref)? = schema.object?["$ref"] else { continue }
                        let refName = ref.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
                        if !refName.isEmpty, try get(components, refName)?.isTruthy != true {
                            messages.append(
                                "In context=('paths', '\(path)', '\(httpMethod)', '\(statusCode)', 'response', 'content', 'application/json', 'schema'), reference to unknown component \(refName); using empty schema"
                            )
                        }
                    }
                }
            }

            return Validation(
                status: true,
                message: messages.isEmpty ? "OpenAPI spec is valid." : messages.joined(separator: "\n"),
                spec: parsed,
                serverURL: url.jsString
            )
        } catch {
            return failure(parseFailure)
        }
    }

    // MARK: - openapiToFunction

    private static let httpMethods: Set<String> = ["get", "put", "post", "delete", "options", "head", "patch", "trace"]
    private static let schemaDepthLimit = 64
    private static let schemaWorkLimit = 50_000

    private struct Field {
        let name: String
        let location: String
        let schema: OpenAPIValue
        let required: Bool
        let description: OpenAPIValue?
    }

    public static func functions(from spec: OpenAPIValue) throws -> Functions {
        var converter = Converter(components: try get(spec, "components"))
        return try converter.convert(spec)
    }

    private struct Converter {
        let components: OpenAPIValue?
        var budget = LibreChatAgentActions.schemaWorkLimit

        init(components: OpenAPIValue?) {
            self.components = components
        }

        mutating func convert(_ spec: OpenAPIValue) throws -> Functions {
            var tools: [OpenAPIValue] = []
            var operationKeys: [String] = []
            var operationsByKey: [ExactKey: ActionOperation] = [:]

            var baseURL = ""
            if let servers = try get(spec, "servers"), servers != .null,
               let first = try get(servers, "0"), first != .null,
               let url = try get(first, "url"), url != .null {
                baseURL = url.jsString
            }

            guard let paths = try get(spec, "paths"), paths != .null else { throw ParseError.malformed }
            for (path, pathItem) in paths.jsEntries {
                let pathItemParameters = try get(pathItem, "parameters")

                for (method, operation) in pathItem.jsEntries where httpMethods.contains(method) {
                    let operationIDValue = try get(operation, "operationId")
                    let operationID: OpenAPIValue = operationIDValue?.isTruthy == true
                        ? operationIDValue ?? .null
                        : .string(sanitizeOperationID("\(method)_\(path)"))
                    let summary = try get(operation, "summary")
                    let detail = try get(operation, "description")
                    let description: OpenAPIValue = summary?.isTruthy == true
                        ? summary ?? .null
                        : detail?.isTruthy == true ? detail ?? .null : .string("")
                    let strictValue = try get(operation, "x-strict")
                    let strict: OpenAPIValue = strictValue == nil || strictValue == .null ? .bool(false) : strictValue ?? .null

                    var properties: [(String, OpenAPIValue)] = []
                    var required: [String] = []
                    var additionalProperties: OpenAPIValue?

                    var resolvedSchema = OpenAPIValue.object(OpenAPIObject([]))
                    if let requestBodyValue = try get(operation, "requestBody"), requestBodyValue.isTruthy {
                        let requestBody = try resolveRef(requestBodyValue)
                        let content = try get(requestBody, "content")
                        let contentObject = content == nil || content == .null ? OpenAPIValue.object(OpenAPIObject([])) : content ?? .null
                        let contentType = contentObject.jsEntries.first?.key ?? "undefined"
                        var schema: OpenAPIValue?
                        if let content, content != .null, let media = try get(content, contentType), media != .null {
                            schema = try get(media, "schema")
                        }
                        let body = try resolveRef(schema == nil || schema == .null ? .object(OpenAPIObject([])) : schema ?? .null)
                        let members = try conjuncts(body, depth: 0)
                        resolvedSchema = try get(body, "allOf")?.isTruthy == true ? .object(try mergeFields(members)) : body
                        var policies: [OpenAPIValue] = []
                        for member in members {
                            if let policy = try get(member, "additionalProperties") {
                                policies.append(policy)
                            }
                        }
                        let requiredSet = try uniqueValues(try iterate(try get(resolvedSchema, "required"), nullish: true))
                        if !policies.isEmpty || !requiredSet.isEmpty {
                            let schemas = try policies.filter(\.isJSObject).map { try resolveRef($0) }
                            if !policies.isEmpty {
                                additionalProperties = schemas.count > 1
                                    ? .object(OpenAPIObject([("allOf", .array(schemas))]))
                                    : schemas.first ?? .bool(true)
                            }
                            if policies.contains(.bool(false)) {
                                additionalProperties = .bool(false)
                            }
                            var checks = 0
                            for member in members {
                                guard let additional = try get(member, "additionalProperties"), additional != .bool(true) else {
                                    continue
                                }
                                if additional == .bool(false) {
                                    checks += 1
                                } else if try walkZod(try resolveRef(additional), depth: 0) {
                                    checks += 1
                                }
                            }
                            if checks > schemaDepthLimit {
                                throw ParseError.limit("OpenAPI intersection exceeds the conversion limit")
                            }
                        }
                    }

                    let operationParameters = try arrayMap(try get(operation, "parameters")).map { try resolveRef($0) }
                    var overrides = Set<ExactKey>()
                    for parameter in operationParameters {
                        overrides.insert(ExactKey("\(template(try get(parameter, "in"))):\(template(try get(parameter, "name")))"))
                    }
                    var inherited: [OpenAPIValue] = []
                    for parameter in try arrayMap(pathItemParameters) {
                        let resolved = try resolveRef(parameter)
                        if !overrides.contains(ExactKey("\(template(try get(resolved, "in"))):\(template(try get(resolved, "name")))")) {
                            inherited.append(resolved)
                        }
                    }
                    var fields: [Field] = []
                    for parameter in inherited + operationParameters {
                        guard let name = try get(parameter, "name"), name.isTruthy,
                              let schema = try get(parameter, "schema"), schema.isTruthy
                        else { continue }
                        let location = template(try get(parameter, "in"))
                        fields.append(Field(
                            name: name.jsString,
                            location: location == "cookie" ? "query" : location,
                            schema: try resolveRef(schema),
                            required: try get(parameter, "required")?.isTruthy == true,
                            description: try get(parameter, "description")
                        ))
                    }
                    let bodyProperties = try get(resolvedSchema, "properties")
                    let bodyPropertyHolder = bodyProperties == nil || bodyProperties == .null
                        ? OpenAPIValue.object(OpenAPIObject([])) : bodyProperties ?? .null
                    let bodyRequired = try get(resolvedSchema, "required")
                    let implicit = try uniqueValues(try iterate(bodyRequired, nullish: true))
                        .map(\.jsString)
                        .filter { !hasOwn(bodyPropertyHolder, $0) }
                    fields.insert(contentsOf: implicit.map {
                        Field(name: $0, location: "body", schema: .object(OpenAPIObject([])), required: true, description: nil)
                    }, at: 0)
                    for (name, property) in bodyPropertyHolder.jsEntries {
                        fields.append(Field(
                            name: name,
                            location: "body",
                            schema: try resolveRef(property),
                            required: try includes(bodyRequired, name),
                            description: nil
                        ))
                    }

                    // The last declaration historically owns the flat key, including body fields.
                    var winners: [ExactKey: Int] = [:]
                    for (offset, field) in fields.enumerated() {
                        winners[ExactKey(field.name)] = offset
                    }
                    var reserved = Set(fields.map { ExactKey($0.name) })
                    var collisions = Set<ExactKey>()
                    for (offset, field) in fields.enumerated() {
                        var key = field.name
                        if winners[ExactKey(key)] != offset {
                            collisions.insert(ExactKey(key))
                            let prefix = "\(field.location)_\(key)"
                            key = prefix
                            var suffix = 2
                            while reserved.contains(ExactKey(key)) {
                                try countWork(depth: 0)
                                key = "\(prefix)_\(suffix)"
                                suffix += 1
                            }
                            reserved.insert(ExactKey(key))
                        }
                        if collisions.contains(ExactKey(field.name)) {
                            let schemaDescription = try get(field.schema, "description")
                            let first = field.description == nil || field.description == .null ? schemaDescription : field.description
                            let parts = [first, .string("Request location: \(field.location) (\(field.name)).")]
                                .compactMap { $0 }
                                .filter(\.isTruthy)
                                .map(\.jsString)
                            let spread = field.schema.jsEntries.map { ($0.key, $0.value) }
                            properties.append((key, .object(OpenAPIObject(spread + [("description", .string(parts.joined(separator: " ")))]))))
                        } else {
                            properties.append((key, field.schema))
                        }
                        if field.required {
                            required.append(key)
                        }
                    }

                    var parameters: [(String, OpenAPIValue)] = [
                        ("type", .string("object")),
                        ("properties", .object(OpenAPIObject(properties))),
                        ("required", .array(required.map(OpenAPIValue.string))),
                    ]
                    if strict.isTruthy {
                        parameters.append(("additionalProperties", .bool(false)))
                    } else if let additionalProperties {
                        parameters.append(("additionalProperties", additionalProperties))
                    }
                    var function: [(String, OpenAPIValue)] = [
                        ("name", operationID),
                        ("description", description),
                        ("parameters", .object(OpenAPIObject(parameters))),
                    ]
                    if strict.isTruthy {
                        function.append(("strict", strict))
                    }
                    tools.append(.object(OpenAPIObject([("type", .string("function")), ("function", .object(OpenAPIObject(function)))])))

                    let key = operationID.jsString
                    if operationsByKey[ExactKey(key)] == nil {
                        operationKeys.append(key)
                    }
                    operationsByKey[ExactKey(key)] = ActionOperation(name: key, method: method, path: path, domain: baseURL)
                }
            }

            let integerKeys = operationKeys.filter(OpenAPIObject.isArrayIndex).sorted { (UInt32($0) ?? 0) < (UInt32($1) ?? 0) }
            let orderedKeys = integerKeys + operationKeys.filter { !OpenAPIObject.isArrayIndex($0) }
            return Functions(tools: tools, operations: orderedKeys.compactMap { operationsByKey[ExactKey($0)] })
        }

        // MARK: Schema helpers

        mutating func countWork(depth: Int) throws {
            budget -= 1
            if budget < 0 || depth > LibreChatAgentActions.schemaDepthLimit {
                throw ParseError.limit("OpenAPI schema exceeds the conversion limit")
            }
        }

        func resolveRef(_ value: OpenAPIValue) throws -> OpenAPIValue {
            var current = value
            var depth = 0
            while true {
                guard current.isJSObject, current != .null else { throw ParseError.malformed }
                guard let object = current.object, object.has("$ref"), let components, components.isTruthy else {
                    return current
                }
                depth += 1
                if depth > LibreChatAgentActions.schemaDepthLimit {
                    throw ParseError.limit("OpenAPI reference chain exceeds the depth limit")
                }
                guard case let .string(ref)? = object["$ref"] else { throw ParseError.malformed }
                let trimmed = ref.hasPrefix("#/components/") ? String(ref.dropFirst("#/components/".count)) : ref
                var resolved = components
                for segment in trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init) {
                    guard resolved.isJSObject, resolved != .null, hasOwn(resolved, segment),
                          let next = try get(resolved, segment)
                    else { throw ParseError.unresolvedReference(ref) }
                    resolved = next
                }
                current = resolved
            }
        }

        /// Every schema in an `allOf` conjunction, each object once.
        mutating func conjuncts(_ root: OpenAPIValue, depth: Int) throws -> [OpenAPIValue] {
            var seen = Set<ObjectIdentifier>()
            var members: [OpenAPIValue] = []
            func visit(_ member: OpenAPIValue, _ level: Int, _ converter: inout Converter) throws {
                try converter.countWork(depth: level)
                if let object = member.object {
                    guard seen.insert(ObjectIdentifier(object)).inserted else { return }
                }
                members.append(member)
                for child in try iterate(try get(member, "allOf"), nullish: true) {
                    try visit(try converter.resolveRef(child), level + 1, &converter)
                }
            }
            try visit(root, depth, &self)
            return members
        }

        mutating func mergeFields(_ members: [OpenAPIValue]) throws -> OpenAPIObject {
            var keys: [String] = []
            var properties: [ExactKey: OpenAPIValue] = [:]
            var required: [OpenAPIValue] = []
            for member in members {
                let memberProperties = try get(member, "properties")
                for (key, value) in (memberProperties == .null ? nil : memberProperties)?.jsEntries ?? [] {
                    try countWork(depth: 0)
                    if let previous = properties[ExactKey(key)] {
                        properties[ExactKey(key)] = .object(OpenAPIObject([("allOf", .array([try resolveRef(previous), try resolveRef(value)]))]))
                    } else {
                        keys.append(key)
                        properties[ExactKey(key)] = value
                    }
                }
                for key in try iterate(try get(member, "required"), nullish: true) {
                    try countWork(depth: 0)
                    if !required.contains(where: { sameValue($0, key) }) {
                        required.append(key)
                    }
                }
            }
            return OpenAPIObject([
                ("properties", .object(OpenAPIObject(keys.map { ($0, properties[ExactKey($0)] ?? .null) }))),
                ("required", .array(required)),
            ])
        }

        /// Mirrors the control flow of `openAPISchemaToZod` so its limits and
        /// reference errors surface the same way. Returns false where it returns undefined.
        mutating func walkZod(_ schema: OpenAPIValue, depth: Int) throws -> Bool {
            var ancestors = Set<ObjectIdentifier>()
            return try walkZod(schema, depth: depth, ancestors: &ancestors)
        }

        private mutating func walkZod(_ schema: OpenAPIValue, depth: Int, ancestors: inout Set<ObjectIdentifier>) throws -> Bool {
            try countWork(depth: depth)
            if let allOf = try get(schema, "allOf"), jsLength(allOf) > 0 {
                let members = try conjuncts(schema, depth: depth)
                var type: OpenAPIValue?
                for member in members {
                    if let memberType = try get(member, "type"), memberType.isTruthy {
                        type = memberType
                        break
                    }
                }
                var objectConstraints = false
                var everyObject = true
                for member in members {
                    let hasProperties = try get(member, "properties")?.isTruthy == true
                    let hasRequired = try get(member, "required")?.isTruthy == true
                    let hasAdditional = try get(member, "additionalProperties") != nil
                    if hasProperties || hasRequired || hasAdditional {
                        objectConstraints = true
                    }
                    if let memberType = try get(member, "type"), memberType.isTruthy, memberType != .string("object") {
                        everyObject = false
                    }
                }
                if (type == .string("object") || (type == nil && objectConstraints)) && everyObject {
                    let object = try mergeFields(members)
                    _ = try walkZod(.object(object.setting("type", .string("object"))), depth: depth + 1, ancestors: &ancestors)
                    var intersections = 0
                    for member in members {
                        guard let additional = try get(member, "additionalProperties"), additional != .bool(true) else {
                            continue
                        }
                        intersections += 1
                        if intersections > LibreChatAgentActions.schemaDepthLimit {
                            throw ParseError.limit("OpenAPI intersection exceeds the conversion limit")
                        }
                        if additional != .bool(false) {
                            _ = try walkZod(try resolveRef(additional), depth: depth + 1, ancestors: &ancestors)
                        }
                    }
                    return true
                }
                if members.count > LibreChatAgentActions.schemaDepthLimit {
                    throw ParseError.limit("OpenAPI intersection exceeds the conversion limit")
                }
                for member in members {
                    let identity = member.object.map(ObjectIdentifier.init)
                    if let identity, ancestors.contains(identity) {
                        continue
                    }
                    if let identity { ancestors.insert(identity) }
                    let pairs = (type.map { [("type", $0)] } ?? []) + member.jsEntries.filter { $0.key != "allOf" }.map { ($0.key, $0.value) }
                    _ = try walkZod(.object(OpenAPIObject(pairs)), depth: depth + 1, ancestors: &ancestors)
                    if let identity { ancestors.remove(identity) }
                }
                return true
            }
            let type = try get(schema, "type")
            let properties = try get(schema, "properties")
            if type == .string("object"), (properties?.isTruthy == true ? properties ?? .null : .object(OpenAPIObject([]))).jsEntries.isEmpty {
                return false
            }
            switch type?.jsString {
            case "array":
                if let items = try get(schema, "items"), items.isTruthy {
                    _ = try walkZod(items, depth: depth + 1, ancestors: &ancestors)
                }
            case "object":
                if let properties, properties.isTruthy {
                    let schemaRequired = try get(schema, "required")
                    for (key, value) in properties.jsEntries {
                        _ = try walkZod(value, depth: depth + 1, ancestors: &ancestors)
                        if schemaRequired?.isTruthy == true {
                            _ = try includes(schemaRequired, key)
                        }
                        _ = try get(value, "description")
                    }
                }
            default:
                break
            }
            return true
        }
    }

    // MARK: - JavaScript semantics

    /// Property access: undefined (nil) for a missing key, a TypeError on null.
    static func get(_ value: OpenAPIValue, _ key: String) throws -> OpenAPIValue? {
        switch value {
        case .null:
            throw ParseError.malformed
        case let .object(object):
            return object[key]
        case let .array(values):
            if key == "length" { return .number(Double(values.count)) }
            guard OpenAPIObject.isArrayIndex(key), let index = Int(key), index < values.count else { return nil }
            return values[index]
        case let .string(string):
            let units = Array(string.utf16)
            if key == "length" { return .number(Double(units.count)) }
            guard OpenAPIObject.isArrayIndex(key), let index = Int(key), index < units.count else { return nil }
            return .string(String(utf16CodeUnits: [units[index]], count: 1))
        case .bool, .number:
            return nil
        }
    }

    static func get(_ value: OpenAPIValue?, _ key: String) throws -> OpenAPIValue? {
        guard let value else { throw ParseError.malformed }
        return try get(value, key)
    }

    static func hasOwn(_ value: OpenAPIValue, _ key: String) -> Bool {
        switch value {
        case let .object(object): return object.has(key)
        case .array, .string: return (try? get(value, key)) != nil
        default: return false
        }
    }

    static func jsLength(_ value: OpenAPIValue) -> Double {
        switch value {
        case let .array(values): return Double(values.count)
        case let .string(string): return Double(string.utf16.count)
        default: return 0
        }
    }

    /// `for...of` / `new Set(value)`; `nullish` allows undefined and null, as `?? []` and `new Set` do.
    static func iterate(_ value: OpenAPIValue?, nullish: Bool) throws -> [OpenAPIValue] {
        switch value {
        case nil, .null?:
            if nullish { return [] }
            throw ParseError.malformed
        case let .array(values)?:
            return values
        case let .string(string)?:
            return string.map { .string(String($0)) }
        default:
            throw ParseError.malformed
        }
    }

    /// `(value ?? []).map(...)`, which needs a real array.
    static func arrayMap(_ value: OpenAPIValue?) throws -> [OpenAPIValue] {
        switch value {
        case nil, .null?: return []
        case let .array(values)?: return values
        default: throw ParseError.malformed
        }
    }

    static func uniqueValues(_ values: [OpenAPIValue]) throws -> [OpenAPIValue] {
        var result: [OpenAPIValue] = []
        for value in values where !result.contains(where: { sameValue($0, value) }) {
            result.append(value)
        }
        return result
    }

    /// SameValueZero, with strings compared by code units as JavaScript does.
    static func sameValue(_ lhs: OpenAPIValue, _ rhs: OpenAPIValue) -> Bool {
        switch (lhs, rhs) {
        case let (.string(left), .string(right)): return ExactKey(left) == ExactKey(right)
        case let (.object(left), .object(right)): return left === right
        case (.array, .array): return false
        default: return lhs == rhs
        }
    }

    /// `value?.includes(name)` on an array or a string.
    static func includes(_ value: OpenAPIValue?, _ name: String) throws -> Bool {
        switch value {
        case nil, .null?: return false
        case let .array(values)?: return values.contains { sameValue($0, .string(name)) }
        case let .string(string)?:
            let haystack = Array(string.utf16)
            let needle = Array(name.utf16)
            guard !needle.isEmpty else { return true }
            guard needle.count <= haystack.count else { return false }
            return (0...(haystack.count - needle.count)).contains { haystack[$0..<$0 + needle.count].elementsEqual(needle) }
        default: throw ParseError.malformed
        }
    }

    static func template(_ value: OpenAPIValue?) -> String {
        value?.jsString ?? "undefined"
    }

    static func sanitizeOperationID(_ input: String) -> String {
        String(input.unicodeScalars.filter { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-")
        }.map(Character.init))
    }
}
