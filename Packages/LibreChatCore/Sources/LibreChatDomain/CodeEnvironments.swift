import Foundation

/// What a paired code worker may do without asking (`allow`), after asking
/// (`ask`), or never (`deny`).
public enum CodeEnvironmentPermission: String, Codable, CaseIterable, Hashable, Sendable {
    case allow, ask, deny
}

/// The two permissions a user may set on their own worker.
public enum CodeEnvironmentPermissionCategory: String, CaseIterable, Hashable, Sendable {
    case fileWrite, commandExecution
}

/// The choices the deployment offers for one permission.
public struct CodeEnvironmentPermissionField: Codable, Hashable, Sendable {
    public var allowed: [CodeEnvironmentPermission]
    public var `default`: CodeEnvironmentPermission

    public init(allowed: [CodeEnvironmentPermission], default: CodeEnvironmentPermission = .ask) {
        self.allowed = allowed
        self.default = `default`
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Unknown decisions from a newer server are skipped, not fatal.
        let raw = try container.decodeIfPresent([String].self, forKey: .allowed) ?? []
        allowed = raw.compactMap(CodeEnvironmentPermission.init(rawValue:))
        let fallback = try container.decodeIfPresent(String.self, forKey: .default)
        self.default = fallback.flatMap(CodeEnvironmentPermission.init(rawValue:)) ?? .ask
    }

    /// The web's `effectivePermission`: the saved choice while the deployment
    /// still allows it, otherwise its default.
    public func effective(_ configured: CodeEnvironmentPermission?) -> CodeEnvironmentPermission {
        if let configured, allowed.contains(configured) { return configured }
        return self.default
    }
}

public struct CodeEnvironmentPermissions: Codable, Hashable, Sendable {
    public var fileWrite: CodeEnvironmentPermissionField?
    public var commandExecution: CodeEnvironmentPermissionField?

    public init(fileWrite: CodeEnvironmentPermissionField? = nil, commandExecution: CodeEnvironmentPermissionField? = nil) {
        self.fileWrite = fileWrite
        self.commandExecution = commandExecution
    }

    public subscript(category: CodeEnvironmentPermissionCategory) -> CodeEnvironmentPermissionField? {
        switch category {
        case .fileWrite: fileWrite
        case .commandExecution: commandExecution
        }
    }
}

public struct CodeEnvironmentConfigSchema: Codable, Hashable, Sendable {
    /// What a chat may choose about its workspace on this machine.
    public struct Workspaces: Codable, Hashable, Sendable {
        public var allowCheckoutSelection: Bool?
        public var allowAdditionalWorkspaces: Bool?
        /// Linked-worktree lanes are on unless this is `false`.
        public var linkedWorktrees: Bool?

        public init(allowCheckoutSelection: Bool? = nil, allowAdditionalWorkspaces: Bool? = nil, linkedWorktrees: Bool? = nil) {
            self.allowCheckoutSelection = allowCheckoutSelection
            self.allowAdditionalWorkspaces = allowAdditionalWorkspaces
            self.linkedWorktrees = linkedWorktrees
        }
    }

    public var permissions: CodeEnvironmentPermissions?
    public var workspaces: Workspaces?

    public init(permissions: CodeEnvironmentPermissions? = nil, workspaces: Workspaces? = nil) {
        self.permissions = permissions
        self.workspaces = workspaces
    }
}

public struct CodeEnvironmentSettings: Codable, Hashable, Sendable {
    public struct Permissions: Codable, Hashable, Sendable {
        public var fileWrite: String?
        public var commandExecution: String?

        public init(fileWrite: String? = nil, commandExecution: String? = nil) {
            self.fileWrite = fileWrite
            self.commandExecution = commandExecution
        }
    }

    public var permissions: Permissions?

    public init(permissions: Permissions? = nil) {
        self.permissions = permissions
    }

    public func permission(_ category: CodeEnvironmentPermissionCategory) -> CodeEnvironmentPermission? {
        let raw = switch category {
        case .fileWrite: permissions?.fileWrite
        case .commandExecution: permissions?.commandExecution
        }
        return raw.flatMap(CodeEnvironmentPermission.init(rawValue:))
    }
}

/// One code environment the user can see: a managed one the deployment runs,
/// or a worker they attached from their own machine.
public struct CodeEnvironmentSummary: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var resourceId: String?
    public var name: String
    public var type: String
    public var canEdit: Bool?
    public var canDelete: Bool
    public var configSchema: CodeEnvironmentConfigSchema?
    public var settings: CodeEnvironmentSettings?

    public init(
        id: String,
        resourceId: String? = nil,
        name: String,
        type: String = "attached",
        canEdit: Bool? = nil,
        canDelete: Bool = false,
        configSchema: CodeEnvironmentConfigSchema? = nil,
        settings: CodeEnvironmentSettings? = nil
    ) {
        self.id = id
        self.resourceId = resourceId
        self.name = name
        self.type = type
        self.canEdit = canEdit
        self.canDelete = canDelete
        self.configSchema = configSchema
        self.settings = settings
    }

    /// The permissions the user may change, in the web's order.
    public var editablePermissions: [CodeEnvironmentPermissionCategory] {
        guard canEdit == true, let fields = configSchema?.permissions else { return [] }
        return CodeEnvironmentPermissionCategory.allCases.filter { fields[$0] != nil }
    }
}

/// A control plane a new worker can pair with.
public struct CodeControlPlane: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
}

public struct CodeEnvironmentList: Codable, Hashable, Sendable {
    public var environments: [CodeEnvironmentSummary]
    public var controlPlanes: [CodeControlPlane]

    public init(environments: [CodeEnvironmentSummary] = [], controlPlanes: [CodeControlPlane] = []) {
        self.environments = environments
        self.controlPlanes = controlPlanes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        environments = try container.decodeIfPresent([CodeEnvironmentSummary].self, forKey: .environments) ?? []
        controlPlanes = try container.decodeIfPresent([CodeControlPlane].self, forKey: .controlPlanes) ?? []
    }
}

/// The one-time credentials a new worker pairs with.
public struct CodeWorkerPairing: Codable, Hashable, Sendable {
    public var workerId: String
    public var code: String
    public var expiresAt: String
    public var endpoint: String

    public init(workerId: String, code: String, expiresAt: String, endpoint: String) {
        self.workerId = workerId
        self.code = code
        self.expiresAt = expiresAt
        self.endpoint = endpoint
    }

    /// Nil when the server sent a time this client cannot read; the web then
    /// hides the command at once.
    public var expiry: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: expiresAt) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: expiresAt)
    }
}

public struct CodeEnvironmentPairingResult: Codable, Hashable, Sendable {
    public var environment: CodeEnvironmentSummary
    public var pairing: CodeWorkerPairing
}

public struct CodeEnvironmentEnvelope: Codable, Hashable, Sendable {
    public var environment: CodeEnvironmentSummary
}

public struct CodeEnvironmentStatus: Codable, Hashable, Sendable {
    public enum State: String, Codable, Hashable, Sendable {
        case offline, starting, ready
    }

    public var environmentId: String
    public var status: State
    public var sandboxProfile: String?
    public var runtimes: [String]?
    /// What the worker can do; a machine without it cannot take a new chat yet.
    public var operations: [String]?
    /// The roots the worker registered; nil from a worker without workspaces.
    public var workspaces: [CodeWorkspaceDescriptor]?

    public init(environmentId: String, status: State, sandboxProfile: String? = nil, runtimes: [String]? = nil, operations: [String]? = nil, workspaces: [CodeWorkspaceDescriptor]? = nil) {
        self.environmentId = environmentId
        self.status = status
        self.sandboxProfile = sandboxProfile
        self.runtimes = runtimes
        self.operations = operations
        self.workspaces = workspaces
    }

    /// The web's caption under the status: the sandbox profile, then the runtimes.
    public var caption: String? {
        guard let sandboxProfile else { return nil }
        return ([sandboxProfile] + (runtimes ?? [])).joined(separator: " · ")
    }
}

/// The shell the worker command is written for.
public enum CodeWorkerShell: String, CaseIterable, Hashable, Sendable {
    case posix, powershell

    /// The web's `createCodeWorkerSetupCommand`, with the options the settings
    /// screen passes: a default workspace that may be written to and run commands.
    public func setupCommand(for pairing: CodeWorkerPairing) -> String {
        let pair = "librechat-code pair \(quote(pairing.endpoint)) \(quote(pairing.code)) --worker-id \(quote(pairing.workerId))"
        let run = "librechat-code run --default-workspace --allow-workspace-writes --allow-workspace-commands"
        switch self {
        case .powershell:
            return "\(pair)\n$env:LIBRECHAT_CODE_WORKER_ID = \(quote(pairing.workerId))\n\(run)"
        case .posix:
            return "\(pair)\nLIBRECHAT_CODE_WORKER_ID=\(quote(pairing.workerId)) \(run)"
        }
    }

    private func quote(_ value: String) -> String {
        switch self {
        case .posix: "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
        case .powershell: "'\(value.replacingOccurrences(of: "'", with: "''"))'"
        }
    }
}
