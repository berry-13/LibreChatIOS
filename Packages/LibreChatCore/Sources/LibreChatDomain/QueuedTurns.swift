import Foundation

/// A server-owned queued turn's lifecycle (`agentQueuedTurnStatuses`).
public enum QueuedTurnStatus: String, Codable, Equatable, Hashable, Sendable {
    case queued, claimed, admitted, cancelled, dead
}

/// What the server reports about its queued-turn support.
public enum QueuedTurnCapability: Equatable, Hashable, Sendable {
    case unsupported
    /// `durable` survives a server restart; `process_local` does not.
    case supported(durable: Bool, protocolVersion: Int?)
}

/// The steer a queued turn was promoted from when its run ended unapplied.
public struct QueuedTurnSteer: Codable, Equatable, Hashable, Sendable {
    public var steerID: String
    public var clientSteerID: String
    public var owned: Bool

    public init(steerID: String, clientSteerID: String, owned: Bool = false) {
        self.steerID = steerID
        self.clientSteerID = clientSteerID
        self.owned = owned
    }
}

/// One queued turn as the server reports it (`agentQueuedTurnReceiptSchema`).
public struct QueuedTurnReceipt: Codable, Equatable, Hashable, Sendable {
    public var queuedTurnID: String
    public var clientRequestID: String
    public var conversationID: String
    public var parentMessageID: String
    public var text: String
    public var fileIDs: [String]?
    public var status: QueuedTurnStatus
    /// Immutable queue sequence (`revision` on the wire).
    public var revision: Int
    public var position: Int?
    public var priority: Bool
    public var expectedPredecessorCreatedAt: Int64?
    public var effectivePredecessorCreatedAt: Int64?
    public var generationCreatedAt: Int64?
    public var userMessageID: String?
    public var responseMessageID: String?
    public var rootPredecessor: Bool
    public var failureCode: String?
    public var failureMessage: String?
    public var steer: QueuedTurnSteer?
    public var createdAt: String
    public var updatedAt: String

    public init(
        queuedTurnID: String,
        clientRequestID: String,
        conversationID: String,
        parentMessageID: String,
        text: String,
        fileIDs: [String]? = nil,
        status: QueuedTurnStatus,
        revision: Int,
        position: Int? = nil,
        priority: Bool = false,
        expectedPredecessorCreatedAt: Int64? = nil,
        effectivePredecessorCreatedAt: Int64? = nil,
        generationCreatedAt: Int64? = nil,
        userMessageID: String? = nil,
        responseMessageID: String? = nil,
        rootPredecessor: Bool = false,
        failureCode: String? = nil,
        failureMessage: String? = nil,
        steer: QueuedTurnSteer? = nil,
        createdAt: String,
        updatedAt: String
    ) {
        self.queuedTurnID = queuedTurnID
        self.clientRequestID = clientRequestID
        self.conversationID = conversationID
        self.parentMessageID = parentMessageID
        self.text = text
        self.fileIDs = fileIDs
        self.status = status
        self.revision = revision
        self.position = position
        self.priority = priority
        self.expectedPredecessorCreatedAt = expectedPredecessorCreatedAt
        self.effectivePredecessorCreatedAt = effectivePredecessorCreatedAt
        self.generationCreatedAt = generationCreatedAt
        self.userMessageID = userMessageID
        self.responseMessageID = responseMessageID
        self.rootPredecessor = rootPredecessor
        self.failureCode = failureCode
        self.failureMessage = failureMessage
        self.steer = steer
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// The web's poll rule: a row still waiting, or claimed but not stuck
    /// on an indeterminate admission, will change without user action.
    public var isSettling: Bool {
        status == .queued || (status == .claimed && failureCode != "ADMISSION_INDETERMINATE")
    }
}

/// An uploaded file a queued turn carries (`agentQueuedTurnFileRefSchema`).
public struct QueuedTurnFileReference: Codable, Equatable, Hashable, Sendable {
    public var fileID: String
    public var type: String?
    public var filepath: String?
    public var filename: String?
    public var width: Double?
    public var height: Double?
    public var bytes: Double?

    public init(
        fileID: String,
        type: String? = nil,
        filepath: String? = nil,
        filename: String? = nil,
        width: Double? = nil,
        height: Double? = nil,
        bytes: Double? = nil
    ) {
        self.fileID = fileID
        self.type = type
        self.filepath = filepath
        self.filename = filename
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    private enum CodingKeys: String, CodingKey {
        case fileID = "file_id"
        case type, filepath, filename, width, height, bytes
    }
}

/// A follow-up to hand to the server queue (`enqueueAgentQueuedTurnSchema`).
public struct QueuedTurnRequest: Equatable, Sendable {
    public var conversationID: String
    public var parentMessageID: String
    public var clientRequestID: String
    public var text: String
    public var files: [QueuedTurnFileReference]
    public var quotes: [String]
    public var manualSkills: [String]
    public var reasoningOverride: ReasoningOverride?
    public var priority: Bool
    public var expectedPredecessorCreatedAt: Int64?

    public init(
        conversationID: String,
        parentMessageID: String,
        clientRequestID: String,
        text: String,
        files: [QueuedTurnFileReference] = [],
        quotes: [String] = [],
        manualSkills: [String] = [],
        reasoningOverride: ReasoningOverride? = nil,
        priority: Bool = false,
        expectedPredecessorCreatedAt: Int64? = nil
    ) {
        self.conversationID = conversationID
        self.parentMessageID = parentMessageID
        self.clientRequestID = clientRequestID
        self.text = text
        self.files = files
        self.quotes = quotes
        self.manualSkills = manualSkills
        self.reasoningOverride = reasoningOverride
        self.priority = priority
        self.expectedPredecessorCreatedAt = expectedPredecessorCreatedAt
    }
}

/// How a failed queued-turn call ended, as the web classifies it.
public enum QueuedTurnFailure: Error, Equatable, Sendable {
    /// The server has no queue for this turn: keep the follow-up local.
    case unsupported
    /// The origin refused it, so no row was committed.
    case rejected(code: String?, message: String?)
    /// The row may or may not exist; reconcile by request ID.
    case uncertain
}
