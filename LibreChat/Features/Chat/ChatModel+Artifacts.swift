import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol

extension ChatModel {
    /// Artifact source remains readable during generation recovery, but a
    /// persisted edit is admitted only from an idle, authoritative message
    /// graph. A paused/reconnecting generation still owns the conversation
    /// even when no token is currently streaming.
    func canEditArtifacts(in messageID: MessageID) -> Bool {
        guard artifactEditingEnvironmentIsIdle,
              let message = selectedPersistedAssistantMessage(id: messageID),
              !message.artifactCatalog.isEmpty else { return false }
        var identities = Set<ArtifactIdentity>()
        return message.artifactCatalog.allSatisfy {
            $0.identity.messageID == message.id && identities.insert($0.identity).inserted
        }
    }

    func editArtifact(_ artifact: ParsedArtifact, updatedContent: String) async throws {
        guard artifactEditOperation == nil,
              artifactEditingEnvironmentIsIdle else {
            throw ArtifactEditError.unavailable
        }
        let persistedArtifact = try exactPersistedArtifactForEditing(artifact)
        guard updatedContent != artifact.sourceContent else { return }

        // This final exact lookup is intentionally immediately before the
        // repository call. The sheet's selection is only a display snapshot;
        // it never authorizes a POST after branch/history reconciliation.
        let source = try exactPersistedArtifactForEditing(artifact)
        guard source == persistedArtifact else {
            throw ArtifactEditError.changedOnServer
        }
        let operation = ArtifactEditOperationKey(
            id: UUID(),
            profileID: profileID,
            accountID: accountID,
            conversationID: conversation.id,
            artifact: source
        )
        artifactEditOperation = operation
        defer {
            if artifactEditOperation == operation { artifactEditOperation = nil }
        }

        do {
            let authoritative = try await repository.updateArtifact(ArtifactEditRequest(
                identity: source.identity,
                conversationID: conversation.id,
                originalContent: source.sourceContent,
                updatedContent: updatedContent
            ))
            try Task.checkCancellation()
            guard artifactEditOperation == operation,
                  profileID == operation.profileID,
                  accountID == operation.accountID,
                  conversation.id == operation.conversationID,
                  authoritative.id == source.identity.messageID,
                  authoritative.conversationID == operation.conversationID else {
                throw ArtifactEditError.verificationRequired
            }
            if let index = messages.firstIndex(where: { $0.id == authoritative.id }) {
                messages[index] = authoritative
            } else {
                await reload()
            }
            errorMessage = nil
        } catch {
            if error.isUnauthorized {
                historyState = .unavailable
                installMessages([])
                isShowingCache = false
                await onUnauthorized()
            }
            throw error
        }
    }

    private var artifactEditingEnvironmentIsIdle: Bool {
        state == .loaded
            && routingState == .authoritative
            && historyState == .authoritative
            && !conversation.id.isLocalDraft
            && !isStreaming
            && !isStopping
            && !isRespondingToInteraction
            && activeGeneration == nil
            && (generationSnapshot?.state.isTerminal ?? true)
            && generationSnapshot?.pendingInteraction == nil
            && activeOperationID == nil
            && respondingInteractionKey == nil
            && messageEditOperation == nil
            && messageFeedbackOperation == nil
            && artifactEditOperation == nil
            && promptResubmitOperation == nil
            && responseRegenerationOperation == nil
            && steeringOperation == nil
            && uncertainSteering == nil
            && conversationForkOperation == nil
            && followUpOperation == nil
            && uncertainConversationForkTargets.isEmpty
            && uncertainFeedbackTargets.isEmpty
            && hasValidMessageTree
    }

    /// Resolves only a single, currently selected assistant message from the
    /// persisted complete graph. A matching ID in a stale sheet or a different
    /// branch is not enough to authorize an artifact mutation.
    private func selectedPersistedAssistantMessage(id: MessageID) -> ChatMessage? {
        let persisted = messages.filter {
            $0.id == id && $0.conversationID == conversation.id
        }
        guard persisted.count == 1,
              let visible = visibleMessages.first(where: { $0.id == id }),
              visible == persisted[0],
              !Self.isUnsavedMessageID(persisted[0].id),
              persisted[0].isUnfinished != true,
              case .assistant = persisted[0].author else {
            return nil
        }
        return persisted[0]
    }

    /// Revalidates every persisted coordinate used by an artifact POST. A
    /// missing message is distinct from a source/coordinate mismatch so the
    /// editor can preserve its draft and explain the safe next action.
    private func exactPersistedArtifactForEditing(
        _ artifact: ParsedArtifact
    ) throws -> ParsedArtifact {
        guard let message = selectedPersistedAssistantMessage(
            id: artifact.identity.messageID
        ) else {
            if messages.contains(where: {
                $0.id == artifact.identity.messageID && $0.conversationID == conversation.id
            }) {
                throw ArtifactEditError.changedOnServer
            }
            throw ArtifactEditError.messageNotFound
        }
        guard canEditArtifacts(in: message.id) else {
            throw ArtifactEditError.unavailable
        }
        let matches = message.artifactCatalog.filter { $0.identity == artifact.identity }
        guard matches.count == 1, matches[0] == artifact else {
            throw ArtifactEditError.changedOnServer
        }
        return matches[0]
    }

    func refreshGeneratedFile(_ file: GeneratedFile) async throws -> GeneratedFile {
        do {
            let updated = try await repository.refreshGeneratedFile(file)
            replaceGeneratedFile(updated)
            errorMessage = nil
            return updated
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            throw error
        }
    }

    func downloadGeneratedFile(_ file: GeneratedFile) async throws -> DownloadedGeneratedFile {
        do {
            let downloaded = try await repository.downloadGeneratedFile(file)
            errorMessage = nil
            return downloaded
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            throw error
        }
    }
}
