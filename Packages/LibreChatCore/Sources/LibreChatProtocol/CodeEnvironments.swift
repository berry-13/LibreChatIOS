import Foundation
import LibreChatDomain

/// `/api/code-environments`: the user's paired code workers.
public enum LibreChatCodeEnvironmentsAPI {
    /// The web polls each worker's status this often while it is on screen.
    public static let statusInterval: Duration = .seconds(10)
    public static let nameMaxLength = 100

    /// The web shows code environments when the agents endpoint offers
    /// stateful code sessions (`hasStatefulCodeSessions`).
    public static func isAvailable(endpoints: JSONValue) -> Bool {
        let capabilities = endpoints["agents"]?["capabilities"]?.arrayValue ?? []
        return capabilities.contains(.string("stateful_code_sessions"))
    }

    public static func list() -> APIRequest<CodeEnvironmentList> {
        APIRequest(path: "api/code-environments", pathComponents: ["api", "code-environments"])
    }

    public static func status(id: String) -> APIRequest<CodeEnvironmentStatus> {
        APIRequest(
            path: "api/code-environments/\(id)/status",
            pathComponents: ["api", "code-environments", id, "status"],
            retryPolicy: .never
        )
    }

    public static func pair(name: String, controlPlaneID: String) throws -> APIRequest<CodeEnvironmentPairingResult> {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !controlPlaneID.isEmpty else {
            throw LibreChatProtocolError.encoding("A code environment needs a name and a control plane.")
        }
        return try APIRequest(
            path: "api/code-environments/pairings",
            pathComponents: ["api", "code-environments", "pairings"],
            body: ["name": String(trimmed.prefix(nameMaxLength)), "controlPlaneId": controlPlaneID]
        )
    }

    /// Sends only the permission that changed, as the web does.
    public static func updatePermission(
        id: String,
        category: CodeEnvironmentPermissionCategory,
        value: CodeEnvironmentPermission
    ) throws -> APIRequest<CodeEnvironmentEnvelope> {
        try APIRequest(
            method: .patch,
            path: "api/code-environments/\(id)/settings",
            pathComponents: ["api", "code-environments", id, "settings"],
            body: ["settings": ["permissions": [category.rawValue: value.rawValue]]]
        )
    }

    /// Revokes the worker, then removes it.
    public static func remove(id: String) -> APIRequest<CodeEnvironmentEnvelope> {
        APIRequest(
            method: .delete,
            path: "api/code-environments/\(id)",
            pathComponents: ["api", "code-environments", id],
            retryPolicy: .never
        )
    }
}
