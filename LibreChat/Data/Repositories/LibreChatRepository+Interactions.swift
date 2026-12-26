import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension LibreChatRepository {
    func stop(_ generation: GenerationHandle) async throws {
        guard generation.profileID == profile.id,
              generation.accountID == (try activeAccountID()) else {
            throw LibreChatProtocolError.unsupported(
                "This reply belongs to another account. Switch to that account to continue it."
            )
        }
        AppLog.generation.info("Generation stop requested.")
        let payload = AbortGenerationRequest(
            streamID: generation.streamID,
            conversationID: generation.conversationID.rawValue,
            generationCreatedAt: generation.generationCreatedAt,
            generationProtocolVersion: generation.protocolVersion
        )
        let request = try APIRequest<AbortGenerationResponseDTO>(
            path: "api/agents/chat/abort",
            headers: [Self.generationProtocolHeader: String(generation.protocolVersion)],
            body: payload,
            retryPolicy: .never
        )
        do {
            let response = try await runtime.restClient.send(request)
            if response.success == true,
               response.settled != true,
               response.persistenceFailed != true {
                AppLog.generation.info("Generation stop accepted; awaiting an authoritative terminal state.")
                if let recoveryEvent = generationDecoder.recoverableSteersEvent(from: response.pendingSteers) {
                    _ = await generationSession.apply(recoveryEvent, to: generation)
                }
                let snapshot = await generationSession.apply(
                    SequencedGenerationEvent(event: .stopRequested),
                    to: generation
                )
                try await persist(snapshot)
                latestSnapshots[generation] = snapshot
            } else {
                AppLog.generation.notice("Generation stop response was already settled or ambiguous; reconciling.")
                _ = try await reconcile(generation)
            }
        } catch let error as LibreChatProtocolError {
            switch error {
            case .httpStatus(404, _, _), .httpStatus(409, _, _):
                AppLog.generation.notice("Generation stop target changed before acknowledgement; reconciling.")
                _ = try await reconcile(generation)
            default:
                AppLog.generation.error("Generation stop failed before an authoritative outcome was established.")
                throw error
            }
        }
    }

    func interactionPayload(
        _ interaction: PendingInteraction, handle: GenerationHandle, fixedAgent: String? = nil,
        toolResolutions: [ToolApprovalResolution]?, answer: String?, batchAnswers: [String: String]?
    ) async throws -> PendingInteractionResponse {
        guard handle.profileID == profile.id,
              handle.accountID == (try activeAccountID()) else {
            throw LibreChatProtocolError.unsupported(
                "This question belongs to another account. Switch to that account to answer it."
            )
        }
        guard let generationCreatedAt = handle.generationCreatedAt else {
            throw LibreChatProtocolError.invalidResponse
        }
        let choice = try validatedChoice(interaction, handle: handle, toolResolutions: toolResolutions,
                                         answer: answer, batchAnswers: batchAnswers)
        // Resolve graph routing only after every user-controlled resolution is
        // locally complete and valid. An incomplete batch must not perform any
        // network request, including a conversation hydration GET.
        let target: ConversationTarget
        if let fixedAgent {
            target = ConversationTarget(endpoint: "agents", agentID: fixedAgent)
        } else if let saved = try await conversation(id: handle.conversationID).target, !saved.endpoint.isEmpty {
            target = saved
        } else {
            throw LibreChatProtocolError.unsupported("This question cannot be answered in the app. Answer it in LibreChat on the web.")
        }
        return PendingInteractionResponse(
            conversationID: handle.conversationID.rawValue,
            generationCreatedAt: generationCreatedAt,
            generationProtocolVersion: handle.protocolVersion,
            actionID: choice.actionId,
            endpoint: target.endpoint,
            agentID: target.agentID,
            decisions: choice.decisions,
            answer: choice.answer,
            answers: choice.answers
        )
    }

    private struct Choice: Encodable, Sendable {
        let actionId: String
        let decisions: [ToolApprovalResolutionPayload]?
        let answer: String?
        let answers: [String: String]?
    }

    // Owner reviews validate the full action against a fresh server snapshot.
    // Only generation submissions have a separate stream handle to match.
    private func validatedChoice(
        _ interaction: PendingInteraction, handle: GenerationHandle?,
        toolResolutions: [ToolApprovalResolution]?, answer: String?, batchAnswers: [String: String]?
    ) throws -> Choice {
        let actionID: String
        var decisions: [ToolApprovalResolutionPayload]?
        var resolvedAnswer: String?
        var resolvedAnswers: [String: String]?
        switch interaction {
        case let .toolApproval(request):
            actionID = request.id
            guard (handle == nil || request.streamID == nil || request.streamID == handle?.streamID),
                  (handle == nil || request.conversationID == nil || request.conversationID == handle?.conversationID),
                  !request.isExpired(),
                  let items = request.items,
                  !items.isEmpty,
                  let toolResolutions,
                  toolResolutions.count == items.count,
                  Set(toolResolutions.map(\.toolCallID)).count == toolResolutions.count,
                  Set(toolResolutions.map(\.toolCallID)) == Set(items.map(\.id)) else {
                throw LibreChatProtocolError.unsupported("The server did not say enough about this tool to approve it here. Decide in LibreChat on the web.")
            }
            let itemsByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
            decisions = try toolResolutions.map { resolution in
                guard let item = itemsByID[resolution.toolCallID],
                      item.arguments != nil,
                      item.allowedDecisions.contains(resolution.decision),
                      resolution.scope == "once" else {
                    throw LibreChatProtocolError.unsupported("The server does not allow this choice for this tool. Choose another one.")
                }
                let trimmedResponse = resolution.responseText?.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedReason = resolution.reason?.trimmingCharacters(in: .whitespacesAndNewlines)
                let editedArguments: [String: JSONValue]?
                switch resolution.decision {
                case .approve:
                    guard resolution.editedArgumentsJSON == nil,
                          trimmedResponse == nil,
                          trimmedReason == nil else {
                        throw LibreChatProtocolError.unsupported("To change something or add a reason, choose Edit arguments, Respond or Reject instead of Approve.")
                    }
                    editedArguments = nil
                case .reject:
                    guard resolution.editedArgumentsJSON == nil,
                          trimmedResponse == nil,
                          (trimmedReason?.utf16.count ?? 0) <= 16_000 else {
                        throw LibreChatProtocolError.unsupported("This reason cannot be sent. Shorten it or leave it out.")
                    }
                    editedArguments = nil
                case .respond:
                    guard resolution.editedArgumentsJSON == nil,
                          let trimmedResponse,
                          !trimmedResponse.isEmpty,
                          trimmedResponse.utf16.count <= 16_000,
                          trimmedReason == nil else {
                        throw LibreChatProtocolError.unsupported("A response between 1 and 16,000 characters is required.")
                    }
                    editedArguments = nil
                case .edit:
                    guard trimmedResponse == nil,
                          trimmedReason == nil,
                          let raw = resolution.editedArgumentsJSON,
                          raw.utf16.count <= 100_000,
                          let data = raw.data(using: .utf8),
                          let value = try? JSONDecoder().decode(JSONValue.self, from: data),
                          let object = value.objectValue else {
                        throw LibreChatProtocolError.unsupported("Edited arguments must be a valid JSON object.")
                    }
                    editedArguments = object
                }
                return ToolApprovalResolutionPayload(
                    toolCallID: resolution.toolCallID,
                    decision: resolution.decision.rawValue,
                    editedArguments: editedArguments,
                    responseText: resolution.decision == .respond ? trimmedResponse : nil,
                    reason: resolution.decision == .reject ? trimmedReason : nil,
                    scope: "once"
                )
            }
        case let .userQuestion(question):
            actionID = question.id
            guard (handle == nil || question.streamID == nil || question.streamID == handle?.streamID),
                  (handle == nil || question.conversationID == nil || question.conversationID == handle?.conversationID) else {
                throw LibreChatProtocolError.unsupported("This question belongs to another reply. Look at the newest one.")
            }
            guard !question.isExpired() else {
                throw LibreChatProtocolError.unsupported("This question has expired. Tap Check status to see what happened.")
            }
            if let items = question.items {
                let itemIDs = items.map(\.id)
                guard !itemIDs.isEmpty,
                      !question.questionIDs.isEmpty,
                      Set(itemIDs).count == itemIDs.count,
                      Set(question.questionIDs).count == question.questionIDs.count,
                      itemIDs.count == question.questionIDs.count,
                      Set(itemIDs) == Set(question.questionIDs) else {
                    throw LibreChatProtocolError.unsupported(
                        "These questions cannot be answered in the app. Answer them in LibreChat on the web."
                    )
                }
            }
            if question.questionIDs.isEmpty {
                guard let answer else {
                    throw LibreChatProtocolError.unsupported("Write or choose an answer to continue.")
                }
                // The view resolves the selected label to the wire value
                // exactly once; remapping here could double-convert when one
                // option's wire value equals another's label.
                guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      answer.utf16.count <= 16_000 else {
                    throw LibreChatProtocolError.unsupported("The answer must be between 1 and 16,000 characters.")
                }
                resolvedAnswer = answer
            } else {
                guard !question.questionIDs.isEmpty,
                      Set(question.questionIDs).count == question.questionIDs.count else {
                    throw LibreChatProtocolError.unsupported(
                        "These questions cannot be answered in the app. Answer them in LibreChat on the web."
                    )
                }
                guard let batchAnswers,
                      Set(batchAnswers.keys) == Set(question.questionIDs),
                      batchAnswers.values.allSatisfy({
                          let value = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                          return !value.isEmpty && value.utf16.count <= 16_000
                      }) else {
                    throw LibreChatProtocolError.unsupported("Answer every question to continue.")
                }
                resolvedAnswers = batchAnswers
            }
        case .externalAuthentication:
            throw LibreChatProtocolError.unsupported(
                "Finish signing in to this service in LibreChat on the web."
            )
        }
        return Choice(actionId: actionID, decisions: decisions, answer: resolvedAnswer, answers: resolvedAnswers)
    }

    func respond(
        to interaction: PendingInteraction,
        handle: GenerationHandle,
        toolResolutions: [ToolApprovalResolution]? = nil,
        answer: String?,
        batchAnswers: [String: String]? = nil
    ) async throws -> GenerationSnapshot {
        let payload = try await interactionPayload(interaction, handle: handle,
            toolResolutions: toolResolutions, answer: answer, batchAnswers: batchAnswers)
        let request = try APIRequest<GenerationResumeResponseDTO>(
            path: "api/agents/chat/resume",
            headers: [Self.generationProtocolHeader: String(handle.protocolVersion)],
            body: payload,
            retryPolicy: .never
        )
        let response: GenerationResumeResponseDTO
        do {
            response = try await runtime.restClient.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as LibreChatProtocolError {
            // The request has crossed the dispatch boundary. Even a 4xx or
            // malformed 2xx response cannot be treated as a safe retry: the
            // server may already have consumed this action. The chat model
            // reconciles the exact handle/action before offering recovery.
            throw PendingInteractionResponseError.postDispatch(error)
        } catch {
            throw PendingInteractionResponseError.postDispatch(
                .transport(error.localizedDescription)
            )
        }
        guard response.status == "resuming",
              response.conversationID == handle.conversationID.rawValue,
              response.streamID == handle.streamID,
              response.generationProtocolVersion == handle.protocolVersion else {
            throw PendingInteractionResponseError.postDispatch(.invalidResponse)
        }
        let snapshot = await generationSession.apply(
            SequencedGenerationEvent(event: .lifecycle(.resumed)),
            to: handle
        )
        latestSnapshots[handle] = snapshot
        do {
            try await persist(snapshot)
        } catch {
            // The server acknowledgement is authoritative. A local checkpoint
            // failure must not turn a consumed action into a resubmittable UI.
            AppLog.persistence.error("Generation resume checkpoint failed after authoritative acknowledgement.")
        }
        return snapshot
    }
}

struct ReviewOwner: Hashable, Sendable {
    let profile: ServerProfileID
    let account: AccountID
    let server: URL
}

extension LibreChatRepository {
    private func checkOwner(_ owner: ReviewOwner) throws {
        try Task.checkCancellation()
        guard profile.id == owner.profile, profile.baseURL == owner.server, accountID == owner.account else {
            throw CancellationError()
        }
    }

    func review(_ id: String, owner: ReviewOwner) async throws -> ResponseReview {
        try checkOwner(owner)
        do {
            let result = try await runtime.restClient.send(ResponseReview.read(id))
            try checkOwner(owner)
            guard result.responseId == id else { throw LibreChatProtocolError.invalidResponse }
            return result
        } catch {
            try checkOwner(owner)
            throw error
        }
    }

    func submitReview(_ original: ResponseReview, owner: ReviewOwner, cancel: Bool,
                      resolutions: [ToolApprovalResolution]?, answer: String?, answers: [String: String]?) async throws {
        try checkOwner(owner)
        guard reviewMutation == nil else { throw LibreChatProtocolError.invalidResponse }
        let operation = UUID()
        reviewMutation = operation
        defer { if reviewMutation == operation { reviewMutation = nil } }
        let current = try await review(original.responseId, owner: owner)
        guard current == original else { throw LibreChatProtocolError.invalidResponse }
        let request: APIRequest<JSONValue>
        if cancel {
            request = try current.cancel()
        } else if let saved = current.pendingDecision {
            request = try current.decision(saved.decision)
        } else {
            guard let interaction = current.interaction() else { throw LibreChatProtocolError.invalidResponse }
            let choice = try validatedChoice(interaction, handle: nil, toolResolutions: resolutions,
                                             answer: answer, batchAnswers: answers)
            let value = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(choice))
            request = try current.decision(value)
        }
        try checkOwner(owner)
        do {
            let receipt = try await runtime.restClient.send(request)
            try checkOwner(owner)
            guard current.accepts(receipt, cancel: cancel) else { throw LibreChatProtocolError.invalidResponse }
        } catch {
            try checkOwner(owner)
            throw error
        }
    }
}
