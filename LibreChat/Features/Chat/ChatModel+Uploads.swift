import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension ChatModel {
    @discardableResult
    func attach(data: Data, filename: String, mimeType: String?) async -> Bool {
        await stagedUpload(PickedAttachment(data: data, filename: filename, mimeType: mimeType)) != nil
    }

    private func stagedUpload(_ picked: PickedAttachment, session: UUID? = nil) async -> PendingUpload? {
        await stagedUpload { manager, chat, target in
            try await manager.stage(
                data: picked.data,
                filename: picked.filename,
                mimeType: picked.mimeType,
                conversationID: chat.id,
                target: target,
                isTemporary: chat.isTemporaryConversation,
                session: session
            )
        }
    }

    private func stagedUpload(
        by stage: @MainActor (UploadManager, LibreChatDomain.Conversation, ConversationTarget) async throws -> PendingUpload
    ) async -> PendingUpload? {
        guard canStageAttachments,
              let uploadManager,
              let target = conversation.target else {
            errorMessage = attachmentDisabledReason ?? "Attachments are not available right now."
            return nil
        }
        let chat = conversation
        let preparation = attachmentPreparation
        do {
            let upload = try await stage(uploadManager, chat, target)
            guard !preparation.isCancelled else {
                await uploadManager.cancel(id: upload.id)
                return nil
            }
            // A new chat gets its real address while its first message is on
            // its way.
            if conversation.id != chat.id {
                await uploadManager.moveUploads(from: chat.id, to: conversation.id)
            }
            // The stream of uploads arrives a moment later. Until then a
            // message could leave without this file.
            let current = await uploadManager.pendingUploads(conversationID: conversation.id)
            if let staged = current.first(where: { $0.id == upload.id }),
               !uploads.contains(where: { $0.id == upload.id }) {
                uploads.append(staged)
            }
            transientNotice = nil
            return upload
        } catch let rejection as FileUploadRejection {
            // Size and count limits surface as a toast: no persistent inline
            // strip, no dismiss button, the composer stays clean.
            transientNotice = rejection.message
        } catch {
            errorMessage = error.userFacingMessage
        }
        return nil
    }

    /// Loads and attaches what someone picked, one after another in their
    /// order. A file that is refused does not stop the others, and its notice
    /// is still there at the end.
    func attachPicked<Pick: Sendable>(
        _ picks: [Pick],
        load: @escaping @Sendable (Pick) async throws -> PickedAttachment
    ) {
        guard !picks.isEmpty else { return }
        // A message still waiting to be sent was tapped without these.
        pendingSend = nil
        preparingAttachmentCount += picks.count
        let preparation = attachmentPreparation
        let earlier = preparation.last
        preparation.last = Task {
            // Loading can outlast the sign-in it was started under.
            let session = await uploadManager?.sessionEpoch
            await earlier?.value
            var refusal: String?
            var failure: String?
            for pick in picks {
                guard !preparation.isCancelled else { return }
                do {
                    let picked = try await load(pick)
                    // The first message is getting its real address; the chat
                    // takes files again right after.
                    while isStreaming, routingState == .unverified, !preparation.isCancelled {
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    guard !preparation.isCancelled else { return }
                    transientNotice = nil
                    let upload = await stagedUpload(picked, session: session)
                    if upload == nil {
                        if let transientNotice { refusal = transientNotice } else { failure = errorMessage }
                    }
                } catch {
                    guard !preparation.isCancelled else { return }
                    failure = error.userFacingMessage
                }
                guard !preparation.isCancelled else { return }
                preparingAttachmentCount -= 1
            }
            if let refusal { transientNotice = refusal }
            if let failure { errorMessage = failure }
        }
    }

    /// Gives up on picks that have not become uploads yet, such as photos
    /// that still come from iCloud.
    func cancelPreparingAttachments() {
        attachmentPreparation.isCancelled = true
        attachmentPreparation.last?.cancel()
        attachmentPreparation = AttachmentPreparation()
        preparingAttachmentCount = 0
    }

    /// Attaches a file already in the user's library.
    func attachExisting(_ file: UploadedFile) async {
        pendingSend = nil
        let preparation = attachmentPreparation
        preparingAttachmentCount += 1
        _ = await stagedUpload { manager, chat, target in
            try await manager.attachExisting(
                file,
                conversationID: chat.id,
                target: target,
                isTemporary: chat.isTemporaryConversation
            )
        }
        if !preparation.isCancelled { preparingAttachmentCount -= 1 }
    }

    func cancelUpload(_ upload: PendingUpload) {
        guard upload.queuedTurnRequestID == nil, !sendingUploadIDs.contains(upload.id) else { return }
        // Gone at once: a message sent right after must not take it along.
        removedUploadIDs.insert(upload.id)
        uploads.removeAll { $0.id == upload.id }
        Task { await uploadManager?.cancel(id: upload.id) }
    }

    func retryUpload(_ upload: PendingUpload) {
        Task {
            do { try await uploadManager?.retry(id: upload.id) }
            catch { errorMessage = error.userFacingMessage }
        }
    }

    func reconcileUpload(_ upload: PendingUpload) {
        Task {
            do {
                try await uploadManager?.reconcileDelivery(id: upload.id)
                errorMessage = nil
            } catch {
                if error.isUnauthorized {
                    await onUnauthorized()
                } else {
                    errorMessage = error.userFacingMessage
                }
            }
        }
    }

    func observeUploads() {
        guard uploadObservationTask == nil, let uploadManager else { return }
        uploadObservationTask = Task { [weak self] in
            let stream = await uploadManager.updates()
            for await uploads in stream {
                let sending = await uploadManager.sendingIDs
                guard let self else { return }
                let queueOwned = self.queueOwnedUploadIDs
                self.uploads = uploads.filter {
                    $0.conversationID == self.conversation.id
                        && $0.queuedTurnRequestID == nil
                        && $0.state != .attached
                        && $0.state != .cancelled
                        && !self.removedUploadIDs.contains($0.id)
                        && (!sending.contains($0.id) || self.sendingUploadIDs.contains($0.id))
                        && !queueOwned.contains($0.id)
                }
            }
        }
    }

    private var queueOwnedUploadIDs: Set<UUID> {
        Set((followUpQueue?.items ?? []).flatMap { item -> [UUID] in
            switch item.state {
            case .delivered, .deliveredWithoutEpoch:
                return []
            default:
                return item.attachments.map(\.uploadID)
            }
        })
    }

    func removeQueueOwnedUploadsFromComposer() {
        let queueOwned = queueOwnedUploadIDs
        uploads.removeAll { queueOwned.contains($0.id) }
    }

    func reconcileQueuedUploadOwnership(_ queue: FollowUpQueueSnapshot) async {
        guard let uploadManager else { return }
        let activeIDs = queue.items.flatMap { item -> [UUID] in
            switch item.state {
            case .delivered, .deliveredWithoutEpoch:
                return []
            default:
                return item.attachments.map(\.uploadID)
            }
        }
        if !activeIDs.isEmpty {
            do {
                try await uploadManager.markQueued(
                    ids: activeIDs,
                    conversationID: conversation.id
                )
            } catch {
                AppLog.uploads.error(
                    "Durable queued attachment ownership could not be fully restored."
                )
            }
        }
        let activeIDSet = Set(activeIDs)
        let deliveredIDs = queue.items.flatMap { item -> [UUID] in
            switch item.state {
            case .delivered, .deliveredWithoutEpoch:
                return item.attachments.map(\.uploadID).filter { !activeIDSet.contains($0) }
            default:
                return []
            }
        }
        if !deliveredIDs.isEmpty {
            await uploadManager.markAttached(
                ids: deliveredIDs,
                conversationID: conversation.id
            )
        }
        removeQueueOwnedUploadsFromComposer()
    }
}

struct PickedAttachment: Sendable {
    let data: Data
    let filename: String
    let mimeType: String?
}

@MainActor
final class AttachmentPreparation {
    var last: Task<Void, Never>?
    var isCancelled = false
}
