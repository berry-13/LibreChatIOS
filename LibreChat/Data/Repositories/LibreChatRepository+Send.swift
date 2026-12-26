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
            throw LibreChatProtocolError.unsupported("You switched accounts before this message was sent. Send it again.")
        }
        let signIn = signInEpoch
        if case .unsupported = profile.capabilities?.generation {
            throw LibreChatProtocolError.unsupported(
                "You can read your chats here, but this server is too old for sending from the app. Ask its owner to update LibreChat."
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
                    "This saved instruction can no longer be sent. Copy its text into a new message."
                )
            }
        } else if !Self.isSafeGenerationMessageID(request.clientMessageID) {
            throw LibreChatProtocolError.encoding(
                "This message could not be prepared. Open another chat, come back, then send it once more."
            )
        }
        switch request.action {
        case .editPromptAndResubmit, .regenerateResponse, .compact:
            guard let generation = profile.capabilities?.generation,
                  case let .resumable(version) = generation,
                  version == Self.generationProtocolVersion else {
                throw LibreChatProtocolError.unsupported(
                    "This does not work right now. Check your connection; if it stays like this, the server may need an update."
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
                "This chat is not up to date. Open another chat, come back, then send."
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
                throw LibreChatProtocolError.unsupported("Send a message first. An empty chat cannot be summarized.")
            }
            let statusCreatedAt = try await rejectActiveGeneration(for: fullConversation.id)
            expectedPredecessorCreatedAt = statusCreatedAt ?? request.expectedPredecessorCreatedAt
            let history = try await messages(conversationID: fullConversation.id)
            guard let leaf = history.first(where: { $0.id == leafMessageID }),
                  leaf.parentMessageID != nil,
                  !history.contains(where: { $0.parentMessageID == leafMessageID }) else {
                throw LibreChatProtocolError.unsupported(
                    "This chat has changed. Load it again, then try again."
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
                    "Wait until this chat is saved, then edit the message."
                )
            }
            guard request.attachments.isEmpty else {
                throw LibreChatProtocolError.unsupported(
                    "Messages with files cannot be edited and sent again in the app yet. Send a new message instead."
                )
            }
            guard !Self.isClientLocalMessageID(sourceUserMessageID) else {
                throw LibreChatProtocolError.unsupported(
                    "This message is not saved yet. Close and refresh the chat, then edit it."
                )
            }
            let statusCreatedAt = try await rejectActiveGeneration(for: fullConversation.id)
            if let expected = request.expectedPredecessorCreatedAt,
               let actual = statusCreatedAt,
               expected != actual {
                throw LibreChatProtocolError.unsupported(
                    "This chat has changed. Close and refresh the chat, then try again."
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
                    "Wait until this chat is saved, then try again."
                )
            }
            guard request.attachments.isEmpty,
                  !Self.isClientLocalMessageID(sourceUserMessageID),
                  !Self.isClientLocalMessageID(targetAssistantMessageID),
                  Self.isSafeGenerationMessageID(sourceUserMessageID),
                  Self.isSafeGenerationMessageID(targetAssistantMessageID) else {
                throw LibreChatProtocolError.unsupported(
                    "Only saved replies can be written again. Wait a moment and try again."
                )
            }
            let statusCreatedAt = try await rejectActiveGeneration(for: fullConversation.id)
            if let expected = request.expectedPredecessorCreatedAt,
               let actual = statusCreatedAt,
               expected != actual {
                throw LibreChatProtocolError.unsupported(
                    "This chat has changed. Close and refresh the chat, then try again."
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
                    "This chat has changed. Close and refresh the chat, then try again."
                )
            }
            selectedParentMessageID = selection.parentMessageID
            let preliminary = Self.preliminaryResponseMessageID(for: targetAssistantMessageID)
            guard Self.isSafeGenerationMessageID(MessageID(rawValue: preliminary)) else {
                throw LibreChatProtocolError.unsupported(
                    "This reply cannot be written again in the app. Send your question again instead."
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
                "This message is too long. Shorten it or send it in parts."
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
                    "This chat is not up to date. Open another chat, come back, then send."
                )
            }
        }
        guard let target = fullConversation.target, !target.endpoint.isEmpty else {
            throw LibreChatProtocolError.unsupported("The model of this chat is not known. Start a new chat and choose one.")
        }
        let endpointPathComponent: String
        switch GenerationEndpointPolicy.route(for: target) {
        case let .resumableV2(component):
            endpointPathComponent = component
        case .unsupported(.assistantsProtocol):
            throw LibreChatProtocolError.unsupported(
                "Chats with assistants can only be read in the app for now. Start a new chat with a model or an agent."
            )
        case .unsupported:
            throw LibreChatProtocolError.unsupported(
                "The app cannot send to this chat’s provider. Start a new chat and choose another model."
            )
        }
        if target.endpoint == "agents", target.agentID?.isEmpty != false {
            throw LibreChatProtocolError.unsupported("The agent of this chat is not known. Start a new chat and choose the agent again.")
        }
        guard target.ephemeralAgent?.isSafeForRequest != false else {
            throw LibreChatProtocolError.unsupported(
                "This model is not set up correctly on the server. Choose another model or tell the server’s owner."
            )
        }

        let validatedManualSkills: [String]
        if request.manualSkills.isEmpty {
            validatedManualSkills = []
        } else {
            guard request.recoverySteerID == nil else {
                throw LibreChatProtocolError.unsupported(
                    "A saved instruction cannot be sent together with Skills. Remove the Skills first."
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
                    "This comparison is no longer available. Choose another model or remove the comparison."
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
            accountID: request.accountID,
            signIn: signIn,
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
                "You can read your chats here, but this server is too old for sending from the app. Ask its owner to update LibreChat."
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
                message: "Another reply may be running in this chat. Wait a moment, then try again."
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
