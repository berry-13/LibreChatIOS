import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension LibreChatRepository {
    func allowsComparison() async -> Bool {
        guard let role = activeUserRole, !role.isEmpty, let account = try? activeAccountID(),
              let result = try? await runtime.restClient.send(APIRequest<JSONValue>(
                  path: "api/roles",
                  pathComponents: ["api", "roles", role]
              )), accountID == account, activeUserRole == role else { return false }
        return result.objectValue?["permissions"]?.objectValue?["MULTI_CONVO"]?.objectValue?["USE"]?.boolValue == true
    }

    func send(_ request: ChatRequest) async throws -> ChatSendOutcome {
        guard request.profileID == profile.id, request.accountID == (try activeAccountID()) else {
            throw LibreChatProtocolError.unsupported("The active LibreChat account changed before this message was sent.")
        }
        if case .unsupported = profile.capabilities?.generation {
            throw LibreChatProtocolError.unsupported(
                "This server can be browsed, but sending requires resumable generation protocol v2."
            )
        }
        if let recoverySteerID = request.recoverySteerID {
            guard case .send = request.action,
                  !request.conversation.id.isLocalDraft,
                  request.clientMessageID.rawValue == recoverySteerID,
                  Self.isValidRecoverySteerIdentifier(recoverySteerID),
                  let predecessor = request.expectedPredecessorCreatedAt,
                  predecessor >= 0,
                  let generation = profile.capabilities?.generation,
                  case let .resumable(version) = generation,
                  version == Self.generationProtocolVersion else {
                throw LibreChatProtocolError.unsupported(
                    "A recovered response direction requires its exact v2 source, message identity, and predecessor epoch."
                )
            }
        } else if !Self.isSafeGenerationMessageID(request.clientMessageID) {
            throw LibreChatProtocolError.encoding(
                "The client message ID is not a safe persisted LibreChat message identifier."
            )
        }
        switch request.action {
        case .editPromptAndResubmit, .regenerateResponse, .compact:
            guard let generation = profile.capabilities?.generation,
                  case let .resumable(version) = generation,
                  version == Self.generationProtocolVersion else {
                throw LibreChatProtocolError.unsupported(
                    "This branch action requires a server whose resumable generation v2 capability has already been verified."
                )
            }
        case .send:
            break
        }

        var selectedParentMessageID = request.parentMessageID.flatMap { parentMessageID in
            Self.isRootParentSentinel(parentMessageID) ? nil : parentMessageID
        }
        if let parentMessageID = selectedParentMessageID,
           Self.isClientLocalMessageID(parentMessageID) {
            throw LibreChatProtocolError.unsupported(
                "The selected branch has not been confirmed by LibreChat. Refresh the conversation before sending."
            )
        }

        let fullConversation = if request.conversation.id.isLocalDraft {
            request.conversation
        } else {
            try await conversation(id: request.conversation.id)
        }
        let isTemporary = fullConversation.isTemporaryConversation
        if isTemporary {
            await registerTemporaryConversation(fullConversation.id)
        }

        let isPromptEdit: Bool
        let isResponseRegenerate: Bool
        var isCompaction = false
        var responseMessageID: String?
        var expectedPredecessorCreatedAt = request.expectedPredecessorCreatedAt
        switch request.action {
        case .send:
            isPromptEdit = false
            isResponseRegenerate = false
        case let .compact(leafMessageID):
            isPromptEdit = false
            isResponseRegenerate = false
            isCompaction = true
            guard !fullConversation.id.isLocalDraft,
                  request.attachments.isEmpty,
                  !Self.isClientLocalMessageID(leafMessageID),
                  Self.isSafeGenerationMessageID(leafMessageID) else {
                throw LibreChatProtocolError.unsupported("Only a confirmed conversation can be compacted.")
            }
            let statusCreatedAt = try await rejectActiveGeneration(for: fullConversation.id)
            expectedPredecessorCreatedAt = statusCreatedAt ?? request.expectedPredecessorCreatedAt
            let history = try await messages(conversationID: fullConversation.id)
            guard let leaf = history.first(where: { $0.id == leafMessageID }),
                  leaf.parentMessageID != nil,
                  !history.contains(where: { $0.parentMessageID == leafMessageID }) else {
                throw LibreChatProtocolError.unsupported(
                    "The conversation changed before it could be compacted. Refresh and try again."
                )
            }
            // The leaf is both the summary's parent and the point the server compacts up to.
            selectedParentMessageID = leafMessageID
            responseMessageID = UUID().uuidString.lowercased() + "_"
        case let .editPromptAndResubmit(sourceUserMessageID):
            isPromptEdit = true
            isResponseRegenerate = false
            guard !fullConversation.id.isLocalDraft else {
                throw LibreChatProtocolError.unsupported(
                    "A prompt can only be edited after LibreChat has confirmed the conversation."
                )
            }
            guard request.attachments.isEmpty else {
                throw LibreChatProtocolError.unsupported(
                    "Prompt edit with new or replayed attachments is not supported yet."
                )
            }
            guard !Self.isClientLocalMessageID(sourceUserMessageID) else {
                throw LibreChatProtocolError.unsupported(
                    "The selected prompt has not been confirmed by LibreChat. Refresh the conversation before editing it."
                )
            }
            let statusCreatedAt = try await rejectActiveGeneration(for: fullConversation.id)
            if let expected = request.expectedPredecessorCreatedAt,
               let actual = statusCreatedAt,
               expected != actual {
                throw LibreChatProtocolError.unsupported(
                    "The conversation changed before this prompt could be resubmitted. Refresh and try again."
                )
            }
            expectedPredecessorCreatedAt = statusCreatedAt ?? request.expectedPredecessorCreatedAt
            let history = try await messages(conversationID: fullConversation.id)
            selectedParentMessageID = try promptEditParent(
                sourceUserMessageID: sourceUserMessageID,
                conversationID: fullConversation.id,
                history: history,
                target: fullConversation.target
            )
        case let .regenerateResponse(sourceUserMessageID, targetAssistantMessageID):
            isPromptEdit = false
            isResponseRegenerate = true
            guard !fullConversation.id.isLocalDraft else {
                throw LibreChatProtocolError.unsupported(
                    "A response can only be regenerated after LibreChat has confirmed the conversation."
                )
            }
            guard request.attachments.isEmpty,
                  !Self.isClientLocalMessageID(sourceUserMessageID),
                  !Self.isClientLocalMessageID(targetAssistantMessageID),
                  Self.isSafeGenerationMessageID(sourceUserMessageID),
                  Self.isSafeGenerationMessageID(targetAssistantMessageID) else {
                throw LibreChatProtocolError.unsupported(
                    "Only confirmed server messages can be regenerated."
                )
            }
            let statusCreatedAt = try await rejectActiveGeneration(for: fullConversation.id)
            if let expected = request.expectedPredecessorCreatedAt,
               let actual = statusCreatedAt,
               expected != actual {
                throw LibreChatProtocolError.unsupported(
                    "The conversation changed before this response could be regenerated. Refresh and try again."
                )
            }
            expectedPredecessorCreatedAt = statusCreatedAt ?? request.expectedPredecessorCreatedAt
            let history = try await messages(conversationID: fullConversation.id)
            let selection = try responseRegenerationSelection(
                sourceUserMessageID: sourceUserMessageID,
                targetAssistantMessageID: targetAssistantMessageID,
                conversationID: fullConversation.id,
                history: history,
                target: fullConversation.target,
                expectedManualSkills: request.manualSkills
            )
            guard request.text == selection.sourceText else {
                throw LibreChatProtocolError.unsupported(
                    "The response source changed before regeneration. Refresh and try again."
                )
            }
            selectedParentMessageID = selection.parentMessageID
            let preliminary = Self.preliminaryResponseMessageID(for: targetAssistantMessageID)
            guard Self.isSafeGenerationMessageID(MessageID(rawValue: preliminary)) else {
                throw LibreChatProtocolError.unsupported(
                    "The selected response identifier cannot be represented safely by LibreChat."
                )
            }
            responseMessageID = preliminary
        }

        // A compaction carries no text of its own.
        guard isCompaction || !request.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LibreChatProtocolError.unsupported("A message cannot be empty.")
        }
        guard request.text.utf16.count <= MessageEditRequest.maximumTextUTF16Length else {
            throw LibreChatProtocolError.unsupported(
                "This message exceeds the native client's maximum text length."
            )
        }

        if selectedParentMessageID == nil,
           !fullConversation.id.isLocalDraft,
           !isPromptEdit,
           !isResponseRegenerate,
           !isCompaction {
            let authoritativeHistory = try await messages(conversationID: fullConversation.id)
            guard authoritativeHistory.isEmpty else {
                throw LibreChatProtocolError.unsupported(
                    "LibreChat has message history, but no selected branch parent was supplied. Refresh the conversation before sending."
                )
            }
        }
        guard let target = fullConversation.target, !target.endpoint.isEmpty else {
            throw LibreChatProtocolError.unsupported("This conversation has no endpoint information.")
        }
        let endpointPathComponent: String
        switch GenerationEndpointPolicy.route(for: target) {
        case let .resumableV2(component):
            endpointPathComponent = component
        case .unsupported(.assistantsProtocol):
            throw LibreChatProtocolError.unsupported(
                "Assistant-endpoint generation is not supported by this native client yet."
            )
        case .unsupported:
            throw LibreChatProtocolError.unsupported(
                "This conversation uses an endpoint family that the native client cannot route safely. Choose a supported target in New Chat."
            )
        }
        if target.endpoint == "agents", target.agentID?.isEmpty != false {
            throw LibreChatProtocolError.unsupported("This agent conversation is missing its agent identifier.")
        }
        guard target.ephemeralAgent?.isSafeForRequest != false else {
            throw LibreChatProtocolError.unsupported(
                "This model specification has an invalid request-scoped tool configuration. Refresh the server policy before sending."
            )
        }

        let validatedManualSkills: [String]
        if request.manualSkills.isEmpty {
            validatedManualSkills = []
        } else {
            guard request.recoverySteerID == nil else {
                throw LibreChatProtocolError.unsupported(
                    "Recovered response directions cannot be combined with a new Skills selection."
                )
            }
            let skillCatalog = try await skillInvocationCatalog(for: target)
            guard skillCatalog.profileID == profile.id,
                  skillCatalog.accountID == request.accountID,
                  skillCatalog.target == target,
                  skillCatalog.isComplete else {
                throw SkillInvocationError.invalidCatalog
            }
            validatedManualSkills = try skillCatalog.validatedSelection(request.manualSkills)
        }

        if let comparison = request.comparison {
            guard case .send = request.action, request.recoverySteerID == nil,
                  case .resumableV2 = GenerationEndpointPolicy.route(for: comparison),
                  request.conversation.target?.hasSameParameterTarget(as: target) == true,
                  await allowsComparison(),
                  try await targetCatalog(recentOptionID: nil).options.contains(where: { $0.target == comparison })
            else {
                throw LibreChatProtocolError.unsupported(
                    "This comparison is no longer available. Choose another target or remove the comparison."
                )
            }
        }

        let clientRequestID = request.clientRequestID
        let messageID = if let recoverySteerID = request.recoverySteerID {
            recoverySteerID
        } else if case let .compact(leafMessageID) = request.action {
            // A compaction's "user message" is the leaf itself, so an error lands under it.
            leafMessageID.rawValue
        } else if isResponseRegenerate {
            switch request.action {
            case let .regenerateResponse(sourceUserMessageID, _): sourceUserMessageID.rawValue
            default: request.clientMessageID.rawValue
            }
        } else {
            request.clientMessageID.rawValue
        }
        let recoveryConversationID = if fullConversation.id.isLocalDraft {
            ConversationID(rawValue: LibreChatGenerationIdentity.newConversationID(
                userID: request.accountID.rawValue,
                clientRequestID: clientRequestID.uuidString
            ))
        } else {
            fullConversation.id
        }
        if isTemporary {
            await registerTemporaryConversation(recoveryConversationID)
        }
        let settings = try await generationParameters(
            for: target, requested: request.conversation, current: fullConversation
        )
        guard request.profileID == profile.id, request.accountID == accountID else { throw CancellationError() }
        try Task.checkCancellation()
        let payload = GenerationStartRequest(
            addedConvo: request.comparison.map(AddedConversation.init),
            text: request.text,
            sender: "User",
            clientTimestamp: ISO8601DateFormatter().string(from: Date()),
            isCreatedByUser: true,
            // Branch selection is client-owned and derived from the exact
            // authoritative message graph. Conversation routing metadata is
            // not a persisted LibreChat branch head and must never override it.
            parentMessageID: selectedParentMessageID?.rawValue
                ?? Self.noParentMessageID,
            conversationID: fullConversation.id.serverValue,
            messageID: messageID,
            endpoint: target.endpoint,
            endpointType: target.endpointType,
            model: target.model,
            agentID: target.agentID,
            assistantID: target.assistantID,
            spec: target.spec,
            promptPrefix: settings.prefix,
            ephemeralAgent: target.ephemeralAgent.map {
                GenerationEphemeralAgentRequest(
                    $0,
                    enableUnspecifiedSkills: !validatedManualSkills.isEmpty
                )
            },
            isTemporary: isTemporary,
            isRegenerate: isResponseRegenerate,
            isContinued: false,
            clientRequestID: clientRequestID.uuidString,
            timezone: TimeZone.current.identifier,
            generationProtocolVersion: Self.generationProtocolVersion,
            files: request.attachments.map { GenerationFileReference(fileID: $0.id) },
            chatProjectID: fullConversation.projectID?.rawValue,
            expectedPredecessorCreatedAt: expectedPredecessorCreatedAt,
            recoverySteerID: request.recoverySteerID,
            overrideUserMessageID: request.recoverySteerID,
            overrideParentMessageID: isResponseRegenerate ? messageID : nil,
            responseMessageID: responseMessageID,
            manualSkills: isResponseRegenerate
                ? validatedManualSkills
                : (validatedManualSkills.isEmpty ? nil : validatedManualSkills),
            quotes: isResponseRegenerate ? [] : nil,
            reasoningOverride: request.reasoningOverride,
            compact: isCompaction ? true : nil,
            codeApprovalMode: request.codeApprovalMode?.rawValue,
            codeEnvironmentMode: request.codeWorkspace?.mode?.rawValue,
            codeWorkspaces: request.codeWorkspace?.workspaces
        )
        let startRequest = try APIRequest<GenerationStartResponseDTO>(
            path: "api/agents/chat",
            pathComponents: ["api", "agents", "chat", endpointPathComponent],
            headers: [Self.generationProtocolHeader: String(Self.generationProtocolVersion)],
            body: ParameterizedBody(payload, parameters: settings.values),
            retryPolicy: .never
        )

        AppLog.generation.info(
            "Generation start requested; protocol=\(Self.generationProtocolVersion, privacy: .public), localDraft=\(fullConversation.id.isLocalDraft, privacy: .public)."
        )

        let receipt = try await startGeneration(
            startRequest,
            conversationID: recoveryConversationID,
            messageID: MessageID(rawValue: messageID),
            allowsActiveDeterministicRecovery: fullConversation.id.isLocalDraft,
            // A compaction's message id is the leaf, which existed before the
            // request, so finding it in history proves nothing was summarized.
            allowsSettledHistoryRecovery: !isResponseRegenerate && !isCompaction
        )

        guard receipt.generationProtocolVersion == Self.generationProtocolVersion else {
            AppLog.generation.error("Generation start rejected because the negotiated protocol was not resumable v2.")
            var capabilities = profile.capabilities ?? ServerCapabilities()
            capabilities.generation = .unsupported(advertisedVersion: receipt.generationProtocolVersion)
            profile.capabilities = capabilities
            try? await cache.save(profile: profile)
            throw LibreChatProtocolError.unsupported(
                "This server can be browsed, but sending requires resumable generation protocol v2."
            )
        }
        var capabilities = profile.capabilities ?? ServerCapabilities()
        capabilities.generation = .resumable(version: Self.generationProtocolVersion)
        profile.capabilities = capabilities
        try? await cache.save(profile: profile)

        let receiptStatus = receipt.status ?? "started"
        let acceptedStatuses = Set(["started", "resumed", "settled", "aborted", "error", "replaced", "predecessor_mismatch"])
        guard acceptedStatuses.contains(receiptStatus),
              let receiptConversationID = receipt.conversationID,
              !receiptConversationID.isEmpty else {
            AppLog.generation.error("Generation start returned an invalid receipt envelope.")
            throw LibreChatProtocolError.invalidResponse
        }
        if receiptStatus == "replaced" || receiptStatus == "predecessor_mismatch" {
            if let winner = try await provenWinnerHandoff(
                receipt: receipt,
                requestedConversationID: recoveryConversationID,
                expectedPredecessorCreatedAt: expectedPredecessorCreatedAt
            ) {
                AppLog.generation.notice(
                    "Generation admission handed off to an independently proven active winner."
                )
                return .handoff(winner)
            }
            throw LibreChatProtocolError.generationConflict(GenerationConflictDetails(
                code: receipt.code,
                status: receiptStatus,
                streamID: receipt.streamID,
                conversationID: receiptConversationID,
                generationCreatedAt: receipt.generationCreatedAt,
                predecessorVerified: receipt.predecessorVerified,
                active: receipt.active,
                generationProtocolVersion: receipt.generationProtocolVersion,
                message: "LibreChat could not verify an active replacement safely. Your draft was restored instead of attaching it."
            ))
        }
        switch receiptStatus {
        case "settled":
            // A terminal admission receipt is not a stream lease. Never
            // manufacture a handle or assign its eventual assistant message
            // to this optimistic submission; history is authoritative.
            return .settled(conversationID: ConversationID(rawValue: receiptConversationID))
        case "aborted":
            return .aborted(conversationID: ConversationID(rawValue: receiptConversationID))
        case "error":
            return .failed(
                conversationID: ConversationID(rawValue: receiptConversationID),
                failure: GenerationFailure(
                    code: receipt.code ?? "generation_failed",
                    message: "LibreChat could not complete this response.",
                    isRecoverable: false
                )
            )
        default:
            break
        }

        guard let streamID = receipt.streamID,
              !streamID.isEmpty,
              streamID == receiptConversationID,
              let generationCreatedAt = receipt.generationCreatedAt,
              generationCreatedAt >= 0 else {
            AppLog.generation.error("Generation start returned invalid resumable coordinates.")
            throw LibreChatProtocolError.invalidResponse
        }

        let handle = GenerationHandle(
            profileID: profile.id,
            accountID: request.accountID,
            clientRequestID: clientRequestID,
            streamID: streamID,
            conversationID: ConversationID(rawValue: receiptConversationID),
            generationCreatedAt: generationCreatedAt,
            protocolVersion: Self.generationProtocolVersion
        )
        let snapshot = GenerationSnapshot(handle: handle)
        try await persist(snapshot)
        await generationSession.install(snapshot)
        latestSnapshots[handle] = snapshot
        initialResume[handle] = receiptStatus == "resumed"
        AppLog.generation.info(
            "Generation start installed; status=\(receiptStatus, privacy: .public), protocol=\(Self.generationProtocolVersion, privacy: .public)."
        )
        return .streaming(handle)
    }
}
