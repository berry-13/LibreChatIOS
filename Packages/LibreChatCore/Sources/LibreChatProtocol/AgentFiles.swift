import Foundation
import LibreChatDomain

public enum AgentFilePurpose: String, CaseIterable, Identifiable, Sendable {
    case context
    case search = "file_search"
    case code = "execute_code"

    public var id: String { rawValue }
}

public struct AgentFileList: Sendable {
    public let agentID: AgentID
    public let files: [AgentFilePurpose: [LibreChatFileDTO]]
    public let enabled: Set<AgentFilePurpose>
    public let tools: AgentToolSelection

    public init(agentID: AgentID, agent: JSONValue, records: [LibreChatFileDTO],
                capabilities: [AgentCapability], endpoints: JSONValue, policy: FileConfigurationDTO) throws {
        guard let object = agent.objectValue, object["id"]?.stringValue == agentID.rawValue else {
            throw LibreChatProtocolError.invalidResponse
        }
        let resources = object["tool_resources"]?.objectValue
        let catalog = Dictionary(grouping: records, by: \.fileID)
        var files: [AgentFilePurpose: [LibreChatFileDTO]] = [:]
        for purpose in AgentFilePurpose.allCases {
            var seen = Set<String>()
            for entry in resources?[purpose.rawValue]?.objectValue?["file_ids"]?.arrayValue ?? [] {
                guard let id = entry.stringValue, !id.isEmpty else { throw LibreChatProtocolError.invalidResponse }
                guard seen.insert(id).inserted else { continue }
                guard let matches = catalog[id], matches.count == 1, let file = matches.first else {
                    throw LibreChatProtocolError.unsupported("Couldn’t load all agent files. Refresh and try again.")
                }
                files[purpose, default: []].append(file)
            }
        }
        self.agentID = agentID
        self.files = files
        self.tools = LibreChatAgentTools.selection(fromAgent: agent)
        let provider = object["provider"]?.stringValue ?? "agents"
        let config = policy.endpoints?[provider] ?? policy.endpoints?["default"]
        var enabled = Set<AgentFilePurpose>()
        if config?.disabled != true {
            if capabilities.contains(.fileSearch) { enabled.insert(.search) }
            if capabilities.contains(.executeCode) { enabled.insert(.code) }
            if endpoints.objectValue?["agents"]?.objectValue?["capabilities"]?.arrayValue?
                .contains(.string("context")) == true {
                enabled.insert(.context)
            }
        }
        self.enabled = enabled
    }

    public static func request(_ id: AgentID) -> APIRequest<[LibreChatFileDTO]> {
        APIRequest(path: "api/files/agent/\(id.rawValue)", pathComponents: ["api", "files", "agent", id.rawValue])
    }

    public func remove(_ file: LibreChatFileDTO, from purpose: AgentFilePurpose) throws -> APIRequest<EmptyResponse> {
        guard let id = file.fileID, let path = file.filepath, !path.isEmpty,
              files[purpose]?.contains(file) == true else { throw LibreChatProtocolError.invalidResponse }
        return try APIRequest(method: .delete, path: "api/files", body: JSONValue.object([
            "agent_id": .string(agentID.rawValue),
            "tool_resource": .string(purpose.rawValue),
            "files": .array([.object(["file_id": .string(id), "filepath": .string(path)])])
        ]))
    }
}
