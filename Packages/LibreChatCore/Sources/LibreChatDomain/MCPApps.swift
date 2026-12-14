import Foundation

/// Domains an MCP App declared for egress (`_meta.ui.csp`), already
/// normalized the way the web host and the sandbox route normalize them.
public struct MCPAppCSP: Codable, Equatable, Hashable, Sendable {
    public var resourceDomains: [String]?
    public var connectDomains: [String]?
    public var frameDomains: [String]?
    public var baseUriDomains: [String]?

    public init(
        resourceDomains: [String]? = nil,
        connectDomains: [String]? = nil,
        frameDomains: [String]? = nil,
        baseUriDomains: [String]? = nil
    ) {
        self.resourceDomains = resourceDomains
        self.connectDomains = connectDomains
        self.frameDomains = frameDomains
        self.baseUriDomains = baseUriDomains
    }

    public var isEmpty: Bool {
        resourceDomains == nil && connectDomains == nil && frameDomains == nil && baseUriDomains == nil
    }
}

/// The browser capabilities the web host grants an App frame. Camera and
/// microphone requests are dropped there too.
public struct MCPAppPermissions: Codable, Equatable, Hashable, Sendable {
    public var geolocation: Bool
    public var clipboardWrite: Bool

    public init(geolocation: Bool = false, clipboardWrite: Bool = false) {
        self.geolocation = geolocation
        self.clipboardWrite = clipboardWrite
    }

    /// The iframe `allow` attribute, or nil when nothing is granted.
    public var allowAttribute: String? {
        var features: [String] = []
        if geolocation { features.append("geolocation") }
        if clipboardWrite { features.append("clipboard-write") }
        return features.isEmpty ? nil : features.joined(separator: "; ")
    }
}

/// One `ui_resources` entry a tool call attached to an assistant message.
public struct MCPAppResource: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var resourceID: String
    public var uri: String
    public var name: String?
    public var mimeType: String?
    /// Inline HTML from `text`, or a decoded base64 `blob`.
    public var inlineHTML: String?
    public var serverName: String?
    public var toolName: String?
    /// Opaque server-issued binding the App callback routes require.
    public var serverBinding: String?
    public var toolCallID: String?
    public var csp: MCPAppCSP?
    public var permissions: MCPAppPermissions?
    /// The tool call's arguments as a JSON object string.
    public var toolArgumentsJSON: String?
    /// The App Bridge tool result (`content`, `structuredContent`, `isError`,
    /// `_meta`) as a JSON object string, nil when the tool reported nothing.
    public var toolResultJSON: String?

    public init(
        resourceID: String,
        uri: String,
        name: String? = nil,
        mimeType: String? = nil,
        inlineHTML: String? = nil,
        serverName: String? = nil,
        toolName: String? = nil,
        serverBinding: String? = nil,
        toolCallID: String? = nil,
        csp: MCPAppCSP? = nil,
        permissions: MCPAppPermissions? = nil,
        toolArgumentsJSON: String? = nil,
        toolResultJSON: String? = nil
    ) {
        self.resourceID = resourceID
        self.uri = uri
        self.name = name
        self.mimeType = mimeType
        self.inlineHTML = inlineHTML
        self.serverName = serverName
        self.toolName = toolName
        self.serverBinding = serverBinding
        self.toolCallID = toolCallID
        self.csp = csp
        self.permissions = permissions
        self.toolArgumentsJSON = toolArgumentsJSON
        self.toolResultJSON = toolResultJSON
    }

    /// Stable identity across re-renders, as the web keys App views.
    public var id: String { "\(toolCallID ?? "")|\(resourceID.isEmpty ? uri : resourceID)" }

    /// Only server-bound resources with the MCP Apps HTML profile run the
    /// App Bridge; anything else is not an App.
    public var isApp: Bool {
        serverName?.isEmpty == false && toolName?.isEmpty == false
            && MCPAppSecurity.isAppMimeType(mimeType)
    }
}

public struct MCPAppCSPLimits: Codable, Equatable, Hashable, Sendable {
    public static let `default` = MCPAppCSPLimits(maxSourcesPerDirective: 32, maxSerializedLength: 4096)

    public var maxSourcesPerDirective: Int
    public var maxSerializedLength: Int

    public init(maxSourcesPerDirective: Int, maxSerializedLength: Int) {
        self.maxSourcesPerDirective = maxSourcesPerDirective > 0 ? maxSourcesPerDirective : 32
        self.maxSerializedLength = maxSerializedLength > 0 ? maxSerializedLength : 4096
    }
}

/// The deployment's `mcpApps` startup policy.
public struct MCPAppsPolicy: Codable, Equatable, Hashable, Sendable {
    public static let defaultActionPreviewChars = 16_384
    public static let defaultMaxActiveViews = 3

    public var enabled: Bool
    /// The dedicated sandbox origin App documents load from.
    public var sandboxURL: URL?
    public var cspLimits: MCPAppCSPLimits
    public var maxActionPreviewChars: Int
    public var maxActiveViews: Int

    public init(
        enabled: Bool,
        sandboxURL: URL? = nil,
        cspLimits: MCPAppCSPLimits = .default,
        maxActionPreviewChars: Int = MCPAppsPolicy.defaultActionPreviewChars,
        maxActiveViews: Int = MCPAppsPolicy.defaultMaxActiveViews
    ) {
        self.enabled = enabled
        self.sandboxURL = sandboxURL
        self.cspLimits = cspLimits
        self.maxActionPreviewChars = maxActionPreviewChars > 0
            ? maxActionPreviewChars : MCPAppsPolicy.defaultActionPreviewChars
        self.maxActiveViews = maxActiveViews > 0 ? maxActiveViews : MCPAppsPolicy.defaultMaxActiveViews
    }
}

/// The web host's MCP App guards, ported rule for rule.
public enum MCPAppSecurity {
    public static let minimumViewHeight: Double = 80
    public static let maximumViewHeight: Double = 4000

    /// `text/html` with a `profile=mcp-app` parameter, matched as the web does.
    public static func isAppMimeType(_ mimeType: String?) -> Bool {
        guard let mimeType else { return false }
        let parts = mimeType.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        guard parts.first?.trimmingCharacters(in: .whitespaces).lowercased() == "text/html" else {
            return false
        }
        for part in parts.dropFirst() {
            guard let separator = part.firstIndex(of: "=") else { continue }
            let name = part[..<separator].trimmingCharacters(in: .whitespaces).lowercased()
            guard name == "profile" else { continue }
            var value = part[part.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            if value.count > 1, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
            }
            if value == "mcp-app" { return true }
        }
        return false
    }

    /// Clamps an App-reported height; nil when it is not a usable number.
    public static func clampedHeight(_ height: Double?) -> Double? {
        guard let height, height.isFinite, height > 0 else { return nil }
        return min(max(height.rounded(), minimumViewHeight), maximumViewHeight)
    }

    private static let sourcePattern = try! NSRegularExpression(
        pattern: #"^(?:(?:https?|wss?)://)?(?:\*\.)?[a-zA-Z0-9][a-zA-Z0-9\-.]*(?::(?:\d{1,5}|\*))?(?:/[^\s;,'"?#]*)?$"#,
        options: [.caseInsensitive]
    )

    private static func matches(_ regex: NSRegularExpression, _ value: String) -> NSTextCheckingResult? {
        regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value))
    }

    private static func normalizedSources(_ value: Any?, limit: Int) -> [String]? {
        guard let entries = value as? [Any] else { return nil }
        var sources: [String] = []
        for entry in entries {
            let source = (entry as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !source.isEmpty, matches(sourcePattern, source) != nil else { continue }
            sources.append(source)
            if sources.count == limit { break }
        }
        return sources.isEmpty ? nil : sources
    }

    /// The canonical declaration for the sandbox URL and host link checks.
    /// Input is a decoded JSON object (`[String: Any]`).
    public static func normalizedCSP(_ value: Any?, limits: MCPAppCSPLimits = .default) -> MCPAppCSP {
        guard let object = value as? [String: Any] else { return MCPAppCSP() }
        let limit = limits.maxSourcesPerDirective
        return MCPAppCSP(
            resourceDomains: normalizedSources(object["resourceDomains"], limit: limit),
            connectDomains: normalizedSources(object["connectDomains"], limit: limit),
            frameDomains: normalizedSources(object["frameDomains"], limit: limit),
            baseUriDomains: normalizedSources(object["baseUriDomains"], limit: limit)
        )
    }

    public static func normalizedCSP(_ csp: MCPAppCSP?, limits: MCPAppCSPLimits = .default) -> MCPAppCSP {
        guard let csp else { return MCPAppCSP() }
        var object: [String: Any] = [:]
        object["resourceDomains"] = csp.resourceDomains
        object["connectDomains"] = csp.connectDomains
        object["frameDomains"] = csp.frameDomains
        object["baseUriDomains"] = csp.baseUriDomains
        return normalizedCSP(object, limits: limits)
    }

    /// The sandbox URL the web host builds: the deployment's sandbox origin,
    /// never the host's own, with the host origin as `parentOrigin`.
    public static func sandboxURL(_ configured: URL?, hostOrigin: URL) -> URL? {
        guard let configured,
              let scheme = configured.scheme?.lowercased(), scheme == "http" || scheme == "https",
              configured.host?.isEmpty == false,
              let host = origin(of: hostOrigin),
              origin(of: configured) != host,
              var components = URLComponents(url: configured, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.percentEncodedQuery = replacingQueryParameter(
            "parentOrigin", with: host, in: components.percentEncodedQuery
        )
        return components.url
    }

    /// Adds the normalized declaration as the sandbox `csp` parameter. A
    /// declaration over the serialized limit is not delivered at all.
    public static func sandboxURL(
        _ sandboxURL: URL,
        csp: MCPAppCSP?,
        limits: MCPAppCSPLimits = .default
    ) -> (url: URL, applied: MCPAppCSP?) {
        guard let csp else { return (sandboxURL, nil) }
        let normalized = normalizedCSP(csp, limits: limits)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(normalized),
              let serialized = String(data: data, encoding: .utf8),
              serialized.count <= limits.maxSerializedLength,
              var components = URLComponents(url: sandboxURL, resolvingAgainstBaseURL: false) else {
            return (sandboxURL, nil)
        }
        components.percentEncodedQuery = replacingQueryParameter(
            "csp", with: serialized, in: components.percentEncodedQuery
        )
        guard let url = components.url else { return (sandboxURL, nil) }
        return (url, normalized)
    }

    /// Strict form encoding: URLComponents leaves `&`, `=` and `+` in
    /// values, which a declared path could carry.
    private static func replacingQueryParameter(_ name: String, with value: String, in query: String?) -> String {
        let unreserved = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let encoded = value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
        var pairs = (query ?? "").split(separator: "&").map(String.init).filter {
            !$0.isEmpty && $0.split(separator: "=", maxSplits: 1).first.map(String.init) != name
        }
        pairs.append("\(name)=\(encoded)")
        return pairs.joined(separator: "&")
    }

    public static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        let defaultPort = scheme == "https" ? 443 : (scheme == "http" ? 80 : nil)
        if let port = url.port, port != defaultPort {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }

    private static let linkHostPattern = try! NSRegularExpression(
        pattern: #"^(https?|wss?)://(\*\.)?([a-zA-Z0-9](?:[a-zA-Z0-9\-.]*[a-zA-Z0-9])?)(?::(\d{1,5}|\*))?$"#,
        options: [.caseInsensitive]
    )

    /// A host-opened link escapes the sandbox policy, so only hosts the App
    /// declared for egress open; no declaration means no links.
    public static func isAllowedLink(_ url: URL, csp: MCPAppCSP?, limits: MCPAppCSPLimits = .default) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        let effective = normalizedCSP(csp, limits: limits)
        let declared = (effective.connectDomains ?? []) + (effective.resourceDomains ?? [])
            + (effective.frameDomains ?? [])
        return declared.contains { matchesDeclaredSource(url, scheme: scheme, entry: $0) }
    }

    private static func matchesDeclaredSource(_ url: URL, scheme: String, entry: String) -> Bool {
        let entry = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = matches(linkHostPattern, entry),
              let schemeRange = Range(match.range(at: 1), in: entry),
              let hostRange = Range(match.range(at: 3), in: entry) else {
            return false
        }
        let declaredScheme = entry[schemeRange].lowercased()
        guard declaredScheme == "http" || declaredScheme == "https", declaredScheme == scheme else {
            return false
        }
        let wildcard = match.range(at: 2).location != NSNotFound
        let declaredPort = Range(match.range(at: 4), in: entry).map { String(entry[$0]) }
        let defaultPort = scheme == "https" ? 443 : 80
        let port = url.port ?? defaultPort
        if declaredPort != "*", port != (declaredPort.flatMap(Int.init) ?? defaultPort) {
            return false
        }
        let host = (url.host ?? "").lowercased()
        let target = entry[hostRange].lowercased()
        if host.isEmpty || host.hasSuffix(".") || isAddressLiteral(host) {
            return false
        }
        guard wildcard else { return host == target }
        return host.count > target.count + 1 && host.hasSuffix(".\(target)")
    }

    private static func isAddressLiteral(_ host: String) -> Bool {
        host.hasPrefix("[") || host.contains(":")
            || host.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") }
    }
}
