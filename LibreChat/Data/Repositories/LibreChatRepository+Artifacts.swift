import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func updateArtifact(_ edit: ArtifactEditRequest) async throws -> ChatMessage {
        guard !edit.conversationID.isLocalDraft,
              !edit.identity.messageID.rawValue.hasPrefix("local-") else {
            throw ArtifactEditError.unavailable
        }
        let request = try LibreChatArtifactAPI.update(
            messageID: edit.identity.messageID,
            index: edit.identity.documentOrderIndex,
            original: edit.originalContent,
            updated: edit.updatedContent,
            isTemporary: edit.isTemporary
        )

        do {
            let response = try await runtime.restClient.send(request)
            let conversationID = response.conversationID
                .flatMap { $0.isEmpty ? nil : ConversationID(rawValue: $0) }
                ?? edit.conversationID
            return try await authoritativeArtifactMessage(
                conversationID: conversationID,
                identity: edit.identity
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let mutationError {
            if mutationError.isUnauthorized { throw mutationError }
            guard Self.artifactMutationRequiresReconciliation(mutationError) else {
                throw mutationError
            }

            do {
                let message = try await authoritativeArtifactMessage(
                    conversationID: edit.conversationID,
                    identity: edit.identity
                )
                guard let artifact = Self.artifact(in: message, identity: edit.identity) else {
                    throw ArtifactEditError.changedOnServer
                }
                if Self.artifactContentsMatch(
                    artifact.sourceContent,
                    edit.updatedContent
                ) {
                    return message
                }
                if !Self.artifactContentsMatch(
                    artifact.sourceContent,
                    edit.originalContent
                ) {
                    throw ArtifactEditError.changedOnServer
                }
                // The authoritative source still matches the submitted
                // original, so the mutation did not apply. Surface the
                // original failure and let the user explicitly retry.
                throw mutationError
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as ArtifactEditError {
                throw error
            } catch let reconciliationError {
                if reconciliationError.isUnauthorized { throw reconciliationError }
                throw ArtifactEditError.verificationRequired
            }
        }
    }

    func refreshGeneratedFile(_ file: GeneratedFile) async throws -> GeneratedFile {
        guard let fileID = file.fileID, !fileID.isEmpty else {
            if file.lifecycle == .failed {
                throw GeneratedFileError.failed(file.previewError)
            }
            throw GeneratedFileError.missingServerIdentifier
        }
        let preview = try await runtime.restClient.send(
            LibreChatGeneratedFileAPI.preview(fileID: fileID)
        )
        return try preview.applying(to: file)
    }

    func downloadGeneratedFile(_ file: GeneratedFile) async throws -> DownloadedGeneratedFile {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        let requestedTransferEpoch = fileTransferEpoch
        let downloaded = try await fileTransfer.downloadGeneratedFile(
            file,
            profileID: requestedProfileID,
            accountID: requestedAccountID
        )
        guard profile.id == requestedProfileID,
              accountID == requestedAccountID,
              fileTransferEpoch == requestedTransferEpoch else {
            try? FileManager.default.removeItem(at: downloaded.localURL)
            throw LibreChatProtocolError.unsupported(
                "This download belongs to an earlier sign-in. Open the file again."
            )
        }
        return downloaded
    }

    private func authoritativeArtifactMessage(
        conversationID: ConversationID,
        identity: ArtifactIdentity
    ) async throws -> ChatMessage {
        let history = try await messages(conversationID: conversationID)
        guard let message = history.first(where: { $0.id == identity.messageID }) else {
            throw ArtifactEditError.messageNotFound
        }
        return message
    }

    private static func artifact(
        in message: ChatMessage,
        identity: ArtifactIdentity
    ) -> ParsedArtifact? {
        if let authoritative = message.artifactCatalog.first(where: { $0.identity == identity }) {
            return authoritative
        }
        var nextDocumentOrderIndex = 0
        for content in message.content {
            guard case let .text(text) = content else { continue }
            let document = ArtifactParser.parse(
                messageID: message.id,
                text: text,
                startingDocumentOrderIndex: nextDocumentOrderIndex
            )
            if let artifact = document.artifacts.first(where: { $0.identity == identity }) {
                return artifact
            }
            nextDocumentOrderIndex = document.nextDocumentOrderIndex
        }
        return nil
    }

    private static func artifactMutationRequiresReconciliation(_ error: Error) -> Bool {
        guard let error = error as? LibreChatProtocolError else { return false }
        return switch error {
        case .transport, .invalidResponse, .decoding, .serverNotReady:
            true
        case let .httpStatus(status, _, _):
            status == 400 || status >= 500
        default:
            false
        }
    }

    /// The server removes one trailing LF from `original` before matching and
    /// inserts a separator LF before the artifact closer when `updated` does
    /// not already end in one. Reconciliation must compare the editor value
    /// using the same one-newline equivalence or an applied edit looks stale.
    private static func artifactContentsMatch(_ left: String, _ right: String) -> Bool {
        func removingOneTrailingNewline(_ value: String) -> String {
            if value.hasSuffix("\r\n") { return String(value.dropLast(2)) }
            if value.hasSuffix("\n") { return String(value.dropLast()) }
            return value
        }
        return removingOneTrailingNewline(left) == removingOneTrailingNewline(right)
    }
}
