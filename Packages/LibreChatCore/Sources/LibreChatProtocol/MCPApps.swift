import Foundation
import LibreChatDomain

/// The App Bridge callback routes (`/api/mcp/app/validate`,
/// `/api/mcp/resources/*`, `/api/mcp/app-tool-call`). Responses are MCP
/// results the host forwards to the App untouched, so they stay raw JSON.
public enum LibreChatMCPAppsAPI {
    public static func validate(serverName: String, serverBinding: String) throws -> APIRequest<JSONValue> {
        try post(["app", "validate"], [
            "serverName": .string(serverName),
            "serverBinding": .string(serverBinding),
        ])
    }

    public static func readResource(
        serverName: String,
        serverBinding: String,
        uri: String
    ) throws -> APIRequest<JSONValue> {
        try post(["resources", "read"], [
            "serverName": .string(serverName),
            "serverBinding": .string(serverBinding),
            "uri": .string(uri),
        ])
    }

    public static func listResources(
        serverName: String,
        serverBinding: String,
        cursor: String?
    ) throws -> APIRequest<JSONValue> {
        var body: [String: JSONValue] = [
            "serverName": .string(serverName),
            "serverBinding": .string(serverBinding),
        ]
        if let cursor { body["cursor"] = .string(cursor) }
        return try post(["resources", "list"], body)
    }

    public static func listResourceTemplates(
        serverName: String,
        serverBinding: String,
        cursor: String?
    ) throws -> APIRequest<JSONValue> {
        var body: [String: JSONValue] = [
            "serverName": .string(serverName),
            "serverBinding": .string(serverBinding),
        ]
        if let cursor { body["cursor"] = .string(cursor) }
        return try post(["resources", "templates", "list"], body)
    }

    public static func callTool(
        serverName: String,
        serverBinding: String,
        toolName: String,
        arguments: JSONValue
    ) throws -> APIRequest<JSONValue> {
        try post(["app-tool-call"], [
            "serverName": .string(serverName),
            "serverBinding": .string(serverBinding),
            "toolName": .string(toolName),
            "arguments": arguments,
        ])
    }

    private static func post(
        _ components: [String],
        _ body: [String: JSONValue]
    ) throws -> APIRequest<JSONValue> {
        try APIRequest(
            method: .post,
            path: (["api", "mcp"] + components).joined(separator: "/"),
            pathComponents: ["api", "mcp"] + components,
            body: JSONValue.object(body)
        )
    }
}

public enum LibreChatMCPApps {
    /// The HTML document of an App resource from a `resources/read` result,
    /// with the content-level `_meta.ui` declarations, as the web reads it.
    public struct ResolvedDocument: Equatable, Sendable {
        public var html: String
        public var csp: MCPAppCSP?
        public var permissions: MCPAppPermissions?

        public init(html: String, csp: MCPAppCSP?, permissions: MCPAppPermissions?) {
            self.html = html
            self.csp = csp
            self.permissions = permissions
        }
    }

    public static func document(fromReadResult result: JSONValue, uri: String) -> ResolvedDocument? {
        guard let item = result.objectValue?["contents"]?.arrayValue?.compactMap(\.objectValue).first(where: {
            $0["uri"]?.stringValue == uri && MCPAppSecurity.isAppMimeType($0["mimeType"]?.stringValue)
        }) else { return nil }
        var html = item["text"]?.stringValue ?? ""
        if html.isEmpty, let blob = item["blob"]?.stringValue {
            html = decodeBase64UTF8(blob) ?? ""
        }
        guard !html.isEmpty else { return nil }
        let ui = item["_meta"]?.objectValue?["ui"]?.objectValue
        return ResolvedDocument(
            html: html,
            csp: ui?["csp"].map(csp(from:)),
            permissions: ui?["permissions"].flatMap(permissions(from:))
        )
    }

    /// The MCP Apps in a `ui_resources` attachment, in order; nil when the
    /// attachment is some other kind. Non-App resources are dropped, as the
    /// web's tool-call selection drops them.
    public static func contents(fromAttachment value: JSONValue) -> [MessageContent]? {
        guard let object = value.objectValue, object["type"]?.stringValue == "ui_resources" else {
            return nil
        }
        let toolCallID = object["toolCallId"]?.stringValue
        let resources = object["ui_resources"]?.arrayValue ?? []
        return resources.compactMap { resource(from: $0, toolCallID: toolCallID) }
            .filter(\.isApp)
            .map(MessageContent.mcpApp)
    }

    static func resource(from value: JSONValue, toolCallID: String?) -> MCPAppResource? {
        guard let object = value.objectValue, let uri = object["uri"]?.stringValue, !uri.isEmpty else {
            return nil
        }
        var inline = object["text"]?.stringValue
        if inline?.isEmpty != false, let blob = object["blob"]?.stringValue, !blob.isEmpty {
            inline = decodeBase64UTF8(blob)
        }
        return MCPAppResource(
            resourceID: object["resourceId"]?.stringValue ?? "",
            uri: uri,
            name: object["name"]?.stringValue,
            mimeType: object["mimeType"]?.stringValue,
            inlineHTML: inline?.isEmpty == false ? inline : nil,
            serverName: object["serverName"]?.stringValue,
            toolName: object["toolName"]?.stringValue,
            serverBinding: object["serverBinding"]?.stringValue,
            toolCallID: toolCallID,
            csp: object["csp"].map(csp(from:)),
            permissions: object["permissions"].flatMap(permissions(from:)),
            toolArgumentsJSON: object["toolArgs"].flatMap { $0.objectValue != nil ? jsonString($0) : nil },
            toolResultJSON: toolResult(from: object).flatMap(jsonString)
        )
    }

    /// `buildAppToolResult`: App-backed resources always produce a result so
    /// the App's tool-result handler fires even for empty output.
    static func toolResult(from object: [String: JSONValue]) -> JSONValue? {
        let structured = object["structuredContent"]?.objectValue
        let content = object["content"]?.arrayValue ?? []
        let meta = object["resultMeta"].flatMap { $0 == .null ? nil : $0 }
        let isError = object["isError"]?.boolValue == true
        let appBacked = object["toolName"]?.stringValue != nil && object["serverName"]?.stringValue != nil
        guard structured != nil || !content.isEmpty || meta != nil || isError || appBacked else { return nil }
        var result: [String: JSONValue] = ["content": .array(content)]
        if let structured { result["structuredContent"] = .object(structured) }
        if isError { result["isError"] = .bool(true) }
        if let meta { result["_meta"] = meta }
        return .object(result)
    }

    /// Validates sources without truncating them: the deployment's
    /// `cspLimits` are applied when the App loads, not when it is decoded.
    static func csp(from value: JSONValue) -> MCPAppCSP {
        MCPAppSecurity.normalizedCSP(
            foundationObject(value),
            limits: MCPAppCSPLimits(maxSourcesPerDirective: .max, maxSerializedLength: .max)
        )
    }

    /// Only geolocation and clipboard writes reach the App frame.
    static func permissions(from value: JSONValue) -> MCPAppPermissions? {
        guard let object = value.objectValue else { return nil }
        let permissions = MCPAppPermissions(
            geolocation: object["geolocation"].map { $0 != .null } ?? false,
            clipboardWrite: object["clipboardWrite"].map { $0 != .null } ?? false
        )
        return permissions.allowAttribute == nil ? nil : permissions
    }

    /// The startup config's `mcpApps` policy; nil when the server omits it.
    public static func policy(from value: JSONValue?) -> MCPAppsPolicy? {
        guard let object = value?.objectValue else { return nil }
        let limits = object["cspLimits"]?.objectValue
        return MCPAppsPolicy(
            enabled: object["enabled"]?.boolValue == true,
            sandboxURL: object["sandboxUrl"]?.stringValue.flatMap { URL(string: $0.trimmingCharacters(in: .whitespaces)) },
            cspLimits: MCPAppCSPLimits(
                maxSourcesPerDirective: limits?["maxSourcesPerDirective"]?.intValue ?? 0,
                maxSerializedLength: limits?["maxSerializedLength"]?.intValue ?? 0
            ),
            maxActionPreviewChars: object["maxActionPreviewChars"]?.intValue ?? 0,
            maxActiveViews: object["maxActiveViews"]?.intValue ?? 0
        )
    }

    public static func jsonString(_ value: JSONValue) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func foundationObject(_ value: JSONValue) -> Any? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    static func decodeBase64UTF8(_ blob: String) -> String? {
        Data(base64Encoded: blob, options: [.ignoreUnknownCharacters]).flatMap { String(data: $0, encoding: .utf8) }
    }
}
