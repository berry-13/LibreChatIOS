import Foundation
import LibreChatDomain
import LibreChatProtocol

struct GenerationEphemeralAgentRequest: Encodable, Sendable {
    let mcp: [String]
    let webSearch: Bool
    let fileSearch: Bool
    let executeCode: Bool
    let artifacts: String
    let memory: Bool
    let skills: Bool?

    init(
        _ configuration: EphemeralAgentConfiguration,
        enableUnspecifiedSkills: Bool = false
    ) {
        mcp = configuration.mcpServers
        webSearch = configuration.webSearch
        fileSearch = configuration.fileSearch
        executeCode = configuration.executeCode
        memory = configuration.memory
        // A model specification's explicit true/false/name scope is resolved
        // server-side from `spec`. Only an omitted model-spec field may be
        // opted into by the request-scoped ephemeral agent.
        skills = configuration.skillScope == nil && enableUnspecifiedSkills
            ? true
            : nil
        switch configuration.artifacts {
        case .disabled:
            artifacts = ""
        case .serverDefault:
            artifacts = "default"
        case let .named(value):
            artifacts = value
        }
    }

    private enum CodingKeys: String, CodingKey {
        case mcp, artifacts, memory, skills
        case webSearch = "web_search"
        case fileSearch = "file_search"
        case executeCode = "execute_code"
    }
}
