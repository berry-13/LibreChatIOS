import Foundation
import LibreChatDomain
import LibreChatProtocol

/// The App Bridge's server callbacks. Every result is an MCP result the
/// host forwards to the App unchanged.
protocol MCPAppRepository: Sendable {
    /// The origin the App host page runs as, which the sandbox checks.
    var mcpAppHostOrigin: URL { get async }
    func validateMCPApp(serverName: String, serverBinding: String) async throws -> Bool
    func readMCPAppResource(serverName: String, serverBinding: String, uri: String) async throws -> JSONValue
    func listMCPAppResources(serverName: String, serverBinding: String, cursor: String?) async throws -> JSONValue
    func listMCPAppResourceTemplates(
        serverName: String,
        serverBinding: String,
        cursor: String?
    ) async throws -> JSONValue
    func callMCPAppTool(
        serverName: String,
        serverBinding: String,
        toolName: String,
        arguments: JSONValue
    ) async throws -> JSONValue
}

extension LibreChatRepository: MCPAppRepository {
    var mcpAppHostOrigin: URL {
        get async { profile.baseURL }
    }

    func validateMCPApp(serverName: String, serverBinding: String) async throws -> Bool {
        _ = try activeAccountID()
        let result = try await runtime.restClient.send(
            LibreChatMCPAppsAPI.validate(serverName: serverName, serverBinding: serverBinding)
        )
        return result.objectValue?["valid"]?.boolValue == true
    }

    func readMCPAppResource(serverName: String, serverBinding: String, uri: String) async throws -> JSONValue {
        _ = try activeAccountID()
        return try await runtime.restClient.send(
            LibreChatMCPAppsAPI.readResource(serverName: serverName, serverBinding: serverBinding, uri: uri)
        )
    }

    func listMCPAppResources(serverName: String, serverBinding: String, cursor: String?) async throws -> JSONValue {
        _ = try activeAccountID()
        return try await runtime.restClient.send(
            LibreChatMCPAppsAPI.listResources(serverName: serverName, serverBinding: serverBinding, cursor: cursor)
        )
    }

    func listMCPAppResourceTemplates(
        serverName: String,
        serverBinding: String,
        cursor: String?
    ) async throws -> JSONValue {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatMCPAppsAPI.listResourceTemplates(
            serverName: serverName,
            serverBinding: serverBinding,
            cursor: cursor
        ))
    }

    func callMCPAppTool(
        serverName: String,
        serverBinding: String,
        toolName: String,
        arguments: JSONValue
    ) async throws -> JSONValue {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatMCPAppsAPI.callTool(
            serverName: serverName,
            serverBinding: serverBinding,
            toolName: toolName,
            arguments: arguments
        ))
    }
}
