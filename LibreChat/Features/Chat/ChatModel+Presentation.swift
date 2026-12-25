import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol

extension ChatModel {
    var visibleMessageEntries: [MessageTree.BranchEntry] { renderProjection.visibleEntries }

    var visibleMessages: [ChatMessage] { renderProjection.visibleMessages }

    var pendingGeneratedFilePreviewSignature: [GeneratedFilePreviewPollingSignature] {
        visibleMessages.flatMap { message in
            message.content.compactMap { content -> GeneratedFilePreviewPollingSignature? in
                guard case let .generatedFile(file) = content,
                      file.lifecycle == .pending,
                      let fileID = file.fileID?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !fileID.isEmpty else { return nil }
                return GeneratedFilePreviewPollingSignature(
                    fileID: fileID,
                    identity: file.identity,
                    messageID: message.id,
                    conversationID: message.conversationID
                )
            }
        }
        .sorted {
            ($0.fileID, $0.messageID.rawValue, $0.identity.resourceID,
             $0.identity.toolCallID ?? "", $0.identity.agentID ?? "")
                < ($1.fileID, $1.messageID.rawValue, $1.identity.resourceID,
                   $1.identity.toolCallID ?? "", $1.identity.agentID ?? "")
        }
    }

    func generatedFile(matching identity: GeneratedFileIdentity) -> GeneratedFile? {
        messages.lazy.flatMap(\.content).compactMap { content -> GeneratedFile? in
            guard case let .generatedFile(file) = content,
                  file.identity == identity else { return nil }
            return file
        }.first
    }

    func synchronizeGeneratedFilePreviewPolling(isActive: Bool) async {
        if generatedFilePreviewPollingCoordinator == nil {
            generatedFilePreviewPollingCoordinator = GeneratedFilePreviewPollingCoordinator(
                repository: repository,
                onUpdate: { @MainActor [weak self] updated in
                    self?.replaceGeneratedFile(updated)
                },
                onUnauthorized: { @MainActor [weak self] in
                    guard let self else { return }
                    await self.onUnauthorized()
                }
            )
        }
        await generatedFilePreviewPollingCoordinator?.synchronize(
            files: pendingGeneratedFilePreviews,
            isActive: isActive
        )
    }

    func stopGeneratedFilePreviewPolling() async {
        await generatedFilePreviewPollingCoordinator?.stop()
        generatedFilePreviewPollingCoordinator = nil
    }

    var hasValidMessageTree: Bool { renderProjection.isStructurallyValid }

    var messageTree: MessageTree { cachedMessageTree }

    var selectedBranchTail: ChatMessage? { renderProjection.visibleMessages.last }

    var activeFollowUpSource: FollowUpSourceContext? {
        guard let handle = activeGeneration,
              owns(handle),
              handle.protocolVersion == 2,
              handle.generationCreatedAt.map({ $0 >= 0 }) == true,
              let snapshot = generationSnapshot,
              snapshot.handle == handle,
              !snapshot.state.isTerminal,
              let userMessageID = snapshot.response?.parentMessageID,
              !Self.isUnsavedMessageID(userMessageID) else { return nil }
        return FollowUpSourceContext(handle: handle, userMessageID: userMessageID)
    }

    /// A root generation is valid only when authoritative history is empty.
    /// Any nonempty history must resolve to an exact, persisted branch tail.
    var hasSendableBranchParent: Bool {
        if messages.isEmpty { return true }
        guard let tail = selectedBranchTail else { return false }
        return !Self.isLocalMessageID(tail.id)
    }

    /// What someone has to do something about. Waiting is shown on the
    /// attachment itself, so the message box does not move for it.
    var uploadNotice: String? {
        let needsAttention = uploads.contains { upload in
            upload.state == .failed || upload.state == .deliveryUncertain
                || (upload.state == .completed && upload.remoteFile == nil)
        }
        return needsAttention ? uploadStatusMessage : nil
    }

    var composerUploads: [PendingUpload] {
        guard isStreaming, !sendingUploadIDs.isEmpty else { return uploads }
        return uploads.filter { !sendingUploadIDs.contains($0.id) }
    }

    var uploadStatusMessage: String? {
        if uploads.contains(where: { $0.state == .deliveryUncertain }) {
            return "An attachment may have reached LibreChat, but its acknowledgement was lost. Check its status or remove it; the file will not be posted again."
        }
        if uploads.contains(where: { $0.state == .failed }) {
            return "Try failed attachments again or remove them before sending."
        }
        if preparingAttachmentCount > 0
            || uploads.contains(where: { $0.state == .staged || $0.state == .uploading }) {
            return "Wait for attachments to finish uploading."
        }
        if uploads.contains(where: { $0.state == .completed && $0.remoteFile == nil }) {
            return "One attachment did not return a valid server file reference."
        }
        return nil
    }

    var followUpAttachmentCandidates: [FollowUpQueuedAttachment]? {
        guard preparingAttachmentCount == 0, let target = conversation.target else { return nil }
        var result: [FollowUpQueuedAttachment] = []
        for upload in uploads {
            guard upload.profileID == profileID,
                  upload.accountID == accountID,
                  upload.conversationID == conversation.id,
                  upload.state == .completed,
                  upload.endpoint == target.endpoint,
                  upload.endpointType == target.endpointType,
                  let file = upload.remoteFile,
                  let attachment = try? FollowUpQueuedAttachment(
                      uploadID: upload.id,
                      file: file
                  ) else { return nil }
            result.append(attachment)
        }
        return result
    }

    // MARK: - Execution target presentation
    //
    // The pill always presents the CONVERSATION's own routing, read straight
    // off the mounted conversation object, never gated on hydration state.
    // Gating these on `routingState == .authoritative` made the selection
    // visually reset to a generic fallback every time a chat page hydrated
    // (switching conversations, reopening a draft, app resume), which read as
    // "the model got deselected" even though the routing itself never changed.

    var executionTargetSpec: String? {
        conversation.target?.spec
    }

    var executionTargetModel: String? {
        conversation.target?.model ?? conversation.model
    }

    var executionSelectedAgentOrAssistant: String? {
        if nonEmpty(conversation.target?.agentID) != nil { return "Selected agent" }
        if nonEmpty(conversation.target?.assistantID) != nil { return "Selected assistant" }
        return nil
    }

    var executionTargetEndpoint: String? {
        conversation.target?.endpoint
    }

    var executionAttachmentState: String? {
        guard !uploads.isEmpty else { return nil }
        if uploads.contains(where: {
            $0.state == .failed
                || $0.state == .deliveryUncertain
                || ($0.state == .completed && $0.remoteFile == nil)
        }) {
            return "needs attention"
        }
        if uploads.contains(where: { $0.state == .staged || $0.state == .uploading }) {
            return "uploading"
        }
        return "ready"
    }

    /// A privacy-bounded description of model-spec execution scope. The
    /// server-owned MCP and artifact identifiers never enter presentation.
    var executionCapabilities: [String]? {
        guard let configuration = conversation.target?.ephemeralAgent,
              configuration.isSafeForRequest else {
            return nil
        }

        var capabilities: [String] = []
        if configuration.webSearch { capabilities.append("Web search") }
        if configuration.fileSearch { capabilities.append("File search") }
        if configuration.executeCode { capabilities.append("Code execution") }
        if configuration.memory { capabilities.append("Memory") }
        if !configuration.mcpServers.isEmpty {
            let count = configuration.mcpServers.count
            capabilities.append("MCP (\(count) \(count == 1 ? "server" : "servers"))")
        }
        if configuration.artifacts != .disabled { capabilities.append("Artifacts") }
        return capabilities
    }
}
