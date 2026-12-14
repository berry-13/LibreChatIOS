import LibreChatProtocol
import SwiftUI

/// The web's "Archive all chats" and "Delete all chats" Data controls.
struct ChatBulkActionRows: View {
    let appModel: AppModel
    /// Reloads the sidebar list after the server changed every chat.
    var onChanged: (() async -> Void)?

    @State private var pendingAction: BulkAction?
    @State private var runningAction: BulkAction?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            row(.archive)
            row(.delete)
        }
        .confirmationDialog(
            pendingAction?.confirmTitle ?? "",
            isPresented: Binding(get: { pendingAction != nil }, set: { if !$0 { pendingAction = nil } }),
            titleVisibility: .visible,
            presenting: pendingAction
        ) { action in
            Button(action.confirmButton, role: .destructive) { Task { await run(action) } }
        } message: { action in
            Text(action.confirmMessage(forcesTemporaryRetention: appModel.forcesTemporaryRetention))
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }),
            presenting: errorMessage
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    private func row(_ action: BulkAction) -> some View {
        Button(role: action == .delete ? .destructive : nil) {
            pendingAction = action
        } label: {
            HStack {
                Label(action.title, systemImage: action.systemImage)
                Spacer()
                if runningAction == action { ProgressView() }
            }
        }
        .disabled(runningAction != nil || appModel.isOffline)
    }

    private func run(_ action: BulkAction) async {
        guard let repository = appModel.repository else { return }
        runningAction = action
        defer { runningAction = nil }
        let expire = appModel.expireSessionCallback()
        do {
            switch action {
            case .archive: try await repository.archiveAllConversations()
            case .delete: try await repository.deleteAllConversations()
            }
            await onChanged?()
        } catch LibreChatProtocolError.unauthorized {
            await expire()
        } catch is CancellationError {
        } catch {
            errorMessage = action.failure
        }
    }
}

private enum BulkAction: Identifiable {
    case archive, delete

    var id: Self { self }

    var title: String {
        switch self {
        case .archive: "Archive all chats"
        case .delete: "Delete all chats"
        }
    }

    var systemImage: String {
        switch self {
        case .archive: "archivebox"
        case .delete: "trash"
        }
    }

    var confirmTitle: String {
        switch self {
        case .archive: "Confirm Archive"
        case .delete: "Confirm Clear"
        }
    }

    var confirmButton: String {
        switch self {
        case .archive: "Archive"
        case .delete: "Delete"
        }
    }

    func confirmMessage(forcesTemporaryRetention: Bool) -> String {
        switch self {
        case .archive where forcesTemporaryRetention:
            "Are you sure you want to archive all chats? Temporary Chat is enabled for all chats by your administrator, so they will not appear under Archived chats and will be deleted automatically."
        case .archive:
            "Are you sure you want to archive all chats? They will be moved out of your chat list and remain available under Archived chats."
        case .delete:
            "Are you sure you want to clear all conversations? This is irreversible."
        }
    }

    var failure: String {
        switch self {
        case .archive: "Failed to archive all chats"
        case .delete: "Error clearing conversations"
        }
    }
}
