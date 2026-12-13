import LibreChatDomain
import SwiftUI

/// One selectable provider in the first page of the two-page target dropdown:
/// a configured spec, the Agents library, or a bare endpoint with its models.
struct TargetProviderGroup: Identifiable, Hashable {
    let id: String
    let name: String
    let iconURL: URL?
    let iconEndpoint: String?
    let systemImage: String
    let options: [ChatTargetOption]

    var category: ChatTargetPickerIndex.Category {
        if id == "agents" { return .agents }
        if id.hasPrefix("spec:") { return .configured }
        return .models
    }

    static func build(from options: [ChatTargetOption]) -> [TargetProviderGroup] {
        var groups: [TargetProviderGroup] = []
        var agentOptions: [ChatTargetOption] = []
        var endpointBuckets: [String: [ChatTargetOption]] = [:]
        var endpointOrder: [String] = []
        // Web parity: the Agents group sits exactly where the first agent
        // option appears in the catalog's order, not pinned to the end.
        var agentGroupIndex: Int?

        for option in options {
            if option.target.agentID != nil || option.target.endpoint == "agents" {
                if agentOptions.isEmpty { agentGroupIndex = groups.count }
                agentOptions.append(option)
            } else if option.id.hasPrefix("spec:") || option.target.spec != nil {
                groups.append(TargetProviderGroup(
                    id: option.id,
                    name: option.label,
                    iconURL: option.iconURL,
                    iconEndpoint: option.iconEndpoint,
                    systemImage: "slider.horizontal.3",
                    options: [option]
                ))
            } else {
                let endpoint = option.target.endpoint
                if endpointBuckets[endpoint] == nil {
                    endpointOrder.append(endpoint)
                }
                endpointBuckets[endpoint, default: []].append(option)
            }
        }

        if !agentOptions.isEmpty, let index = agentGroupIndex {
            // The provider row shows the agents quill glyph; each agent's
            // own avatar appears on the provider's model page.
            groups.insert(
                TargetProviderGroup(
                    id: "agents",
                    name: "My Agents",
                    iconURL: nil,
                    iconEndpoint: nil,
                    systemImage: "person.crop.circle",
                    options: agentOptions
                ),
                at: index
            )
        }
        for endpoint in endpointOrder {
            guard let endpointOptions = endpointBuckets[endpoint],
                  let first = endpointOptions.first else { continue }
            groups.append(TargetProviderGroup(
                id: "endpoint:\(endpoint)",
                name: endpointDisplayName(for: first),
                iconURL: first.iconURL,
                iconEndpoint: first.iconEndpoint,
                systemImage: endpointSymbol(for: endpoint),
                options: endpointOptions
            ))
        }
        return groups
    }

    /// LibreChat-web labels endpoint menu rows through its `alternateName`
    /// table before falling back to the configured display label.
    private static let alternateNames: [String: String] = [
        "openai": "OpenAI",
        "azureopenai": "Azure OpenAI",
        "google": "Google",
        "anthropic": "Anthropic",
        "bedrock": "AWS Bedrock",
        "agents": "My Agents",
        "ollama": "Ollama",
        "deepseek": "DeepSeek",
        "moonshot": "Moonshot",
        "xai": "xAI",
        "helicone": "Helicone",
    ]

    /// Endpoint model labels are "endpointLabel · model"; the provider takes
    /// the endpoint portion.
    private static func endpointDisplayName(for option: ChatTargetOption) -> String {
        if let alternate = alternateNames[option.target.endpoint.lowercased()] {
            return alternate
        }
        if let range = option.label.range(of: " · ") {
            return String(option.label[..<range.lowerBound])
        }
        return option.target.endpoint
    }

    private static func endpointSymbol(for endpoint: String) -> String {
        switch endpoint.lowercased() {
        case "openai": "sparkles"
        case "anthropic": "brain"
        case "google": "circle.hexagongrid"
        default: "server.rack"
        }
    }
}
