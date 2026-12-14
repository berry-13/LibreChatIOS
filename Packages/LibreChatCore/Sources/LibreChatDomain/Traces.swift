import Foundation

/// The provider-neutral conversation trace contract (`types/traces.ts`): the
/// server maps its tracing backend into these shapes. Unknown enum values
/// from a newer server decode as nil or `.span` rather than failing a page.

public enum TraceRecordKind: String, Codable, Hashable, Sendable {
    case agent, generation, tool, span, event
}

/// What a record did in the run, in the application's own terms.
public enum TraceRecordRole: String, Codable, Hashable, Sendable {
    case run, agent, plumbing, model, tools, stepLabel, reasoningLabel, phaseLabel
}

/// `running` marks a record with no end time yet.
public enum TraceStatus: String, Codable, Hashable, Sendable {
    case ok, warning, error, running
}

public struct TraceUsage: Codable, Hashable, Sendable {
    public var input: Double?
    public var output: Double?
    public var total: Double?
    public var reasoning: Double?
    public var cacheRead: Double?
    public var cacheWrite: Double?

    public init(
        input: Double? = nil,
        output: Double? = nil,
        total: Double? = nil,
        reasoning: Double? = nil,
        cacheRead: Double? = nil,
        cacheWrite: Double? = nil
    ) {
        self.input = input
        self.output = output
        self.total = total
        self.reasoning = reasoning
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
    }
}

public struct TraceRecord: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var traceId: String
    /// The response message whose turn produced this record.
    public var messageId: String
    /// Nil for a root; may name a record that is not loaded.
    public var parentId: String?
    public var kind: TraceRecordKind
    public var role: TraceRecordRole?
    public var agentId: String?
    public var tools: [String]?
    public var name: String
    public var model: String?
    /// ISO-8601 timestamps.
    public var startTime: String
    public var endTime: String?
    public var completionStartTime: String?
    public var status: TraceStatus
    public var statusMessage: String?
    public var usage: TraceUsage?
    /// Total cost in USD, when the backend priced the record.
    public var cost: Double?
    /// `title` on records of the turn's title generation.
    public var origin: String?

    public init(
        id: String,
        traceId: String = "",
        messageId: String,
        parentId: String? = nil,
        kind: TraceRecordKind,
        role: TraceRecordRole? = nil,
        agentId: String? = nil,
        tools: [String]? = nil,
        name: String,
        model: String? = nil,
        startTime: String,
        endTime: String? = nil,
        completionStartTime: String? = nil,
        status: TraceStatus = .ok,
        statusMessage: String? = nil,
        usage: TraceUsage? = nil,
        cost: Double? = nil,
        origin: String? = nil
    ) {
        self.id = id
        self.traceId = traceId
        self.messageId = messageId
        self.parentId = parentId
        self.kind = kind
        self.role = role
        self.agentId = agentId
        self.tools = tools
        self.name = name
        self.model = model
        self.startTime = startTime
        self.endTime = endTime
        self.completionStartTime = completionStartTime
        self.status = status
        self.statusMessage = statusMessage
        self.usage = usage
        self.cost = cost
        self.origin = origin
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        traceId = try container.decodeIfPresent(String.self, forKey: .traceId) ?? ""
        messageId = try container.decode(String.self, forKey: .messageId)
        parentId = try container.decodeIfPresent(String.self, forKey: .parentId)
        kind = (try? container.decode(TraceRecordKind.self, forKey: .kind)) ?? .span
        role = try? container.decodeIfPresent(TraceRecordRole.self, forKey: .role)
        agentId = try container.decodeIfPresent(String.self, forKey: .agentId)
        tools = try? container.decodeIfPresent([String].self, forKey: .tools)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        model = try container.decodeIfPresent(String.self, forKey: .model)
        startTime = try container.decode(String.self, forKey: .startTime)
        endTime = try container.decodeIfPresent(String.self, forKey: .endTime)
        completionStartTime = try container.decodeIfPresent(String.self, forKey: .completionStartTime)
        status = (try? container.decode(TraceStatus.self, forKey: .status)) ?? .ok
        statusMessage = try container.decodeIfPresent(String.self, forKey: .statusMessage)
        usage = try? container.decodeIfPresent(TraceUsage.self, forKey: .usage)
        cost = try? container.decodeIfPresent(Double.self, forKey: .cost)
        origin = try container.decodeIfPresent(String.self, forKey: .origin)
    }

    public var isTitle: Bool { origin == "title" }
}

public struct TraceAvailability: Codable, Hashable, Sendable {
    public var available: Bool
    /// Set when the backend cannot decide yet; ask again after this many milliseconds.
    public var retryAfterMs: Double?
}

/// Newest turns first; `nextCursor` loads the next older page.
public struct TracePage: Codable, Hashable, Sendable {
    public var records: [TraceRecord]
    public var nextCursor: String?
    /// Opaque identity of the backend project that served the page.
    public var sourceId: String?
}

public struct TraceContent: Codable, Hashable, Sendable {
    public var value: String
    public var truncated: Bool
}

public struct TraceToolCall: Codable, Hashable, Sendable {
    public var name: String
    public var args: TraceContent?
}

/// One message of a model call's conversation. `role` is system, user,
/// assistant or tool.
public struct TraceMessage: Codable, Hashable, Sendable {
    public var role: String
    public var text: TraceContent?
    public var toolName: String?
    public var toolCalls: [TraceToolCall]?
    public var attachments: [String]?
}

/// What a model call was given, as a conversation; `omitted` counts the
/// older messages left out between the system message and the newest ones.
public struct TracePrompt: Codable, Hashable, Sendable {
    public var messages: [TraceMessage]
    public var total: Int
    public var omitted: Int
    public var tools: [String]?
}

public struct TraceRecordDetail: Codable, Hashable, Sendable {
    public var record: TraceRecord
    /// False when the deployment withholds input, output and metadata.
    public var contentAvailable: Bool
    public var prompt: TracePrompt?
    public var reply: TraceMessage?
    public var input: TraceContent?
    public var output: TraceContent?
    public var metadata: TraceContent?
}

/// The `interface.traceViewer` settings (`resolveTraceViewerConfig`).
public struct TraceViewerSettings: Hashable, Sendable {
    public var enabled: Bool
    public var showInputOutput: Bool
    public var showToolNames: Bool

    public init(enabled: Bool = false, showInputOutput: Bool = false, showToolNames: Bool = false) {
        self.enabled = enabled
        self.showInputOutput = showInputOutput
        self.showToolNames = showToolNames
    }
}
