import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol
import OSLog

extension ChatModel {
    @discardableResult
    func attach(data: Data, filename: String, mimeType: String?) async -> Bool {
        guard canStageAttachments,
              let uploadManager,
              let target = conversation.target else {
            errorMessage = attachmentDisabledReason ?? "Attachments are not available right now."
            return false
        }
        do {
            _ = try await uploadManager.stage(
                data: data,
                filename: filename,
                mimeType: mimeType,
                conversationID: conversation.id,
                target: target,
                isTemporary: conversation.isTemporaryConversation
            )
            transientNotice = nil
            return true
        } catch let rejection as FileUploadRejection {
            // Size and count limits surface as a toast: no persistent inline
            // strip, no dismiss button, the composer stays clean.
            transientNotice = rejection.message
        } catch {
            errorMessage = error.userFacingMessage
        }
        return false
    }

    /// Attaches a file already in the user's library.
    func attachExisting(_ file: UploadedFile) async {
        guard canStageAttachments,
              let uploadManager,
              let target = conversation.target else {
            errorMessage = attachmentDisabledReason ?? "Attachments are not available right now."
            return
        }
        do {
            _ = try await uploadManager.attachExisting(
                file,
                conversationID: conversation.id,
                target: target,
                isTemporary: conversation.isTemporaryConversation
            )
            transientNotice = nil
        } catch let rejection as FileUploadRejection {
            transientNotice = rejection.message
        } catch {
            errorMessage = error.userFacingMessage
        }
    }

    func cancelUpload(_ upload: PendingUpload) {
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
                guard let self else { return }
                let queueOwned = self.queueOwnedUploadIDs
                self.uploads = uploads.filter {
                    $0.conversationID == self.conversation.id
                        && $0.queuedTurnRequestID == nil
                        && $0.state != .attached
                        && $0.state != .cancelled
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
