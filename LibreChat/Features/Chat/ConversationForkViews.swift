import LibreChatDomain
import LibreChatProtocol
import SwiftUI

struct ConversationForkSelection: Identifiable, Equatable, Hashable, Sendable {
    let profileID: ServerProfileID
    let accountID: AccountID
    let sourceConversationID: ConversationID
    let targetMessage: ChatMessage

    var id: String {
        [
            profileID.rawValue,
            accountID.rawValue,
            sourceConversationID.rawValue,
            targetMessage.id.rawValue
        ].joined(separator: "|")
    }
}

enum ConversationForkPresentationError: LocalizedError, Equatable, Sendable {
    case stale
    case invalidResult
    case preflightUnavailable
    case deliveryUncertain
    case rejected
    case sessionExpired

    var errorDescription: String? {
        switch self {
        case .stale:
            "This chat has changed. Close this and choose the message again."
        case .invalidResult:
            "The new chat did not arrive completely. Pull down on the chat list to look for it."
        case .preflightUnavailable:
            "This chat could not be loaded, so no new chat was made. Try again."
        case .deliveryUncertain:
            "The new chat may already exist. Close this and pull down on the chat list to look for it."
        case .rejected:
            "The server did not make the new chat. Try again later."
        case .sessionExpired:
            "You are signed out. Sign in again to continue."
        }
    }

    static func from(_ error: Error) -> Self {
        if let presentation = error as? Self { return presentation }
        if error.isUnauthorized { return .sessionExpired }
        if let forkError = error as? ConversationForkError {
            return switch forkError {
            case .ambiguous: .deliveryUncertain
            case .preflightReadFailed: .preflightUnavailable
            case .profileMismatch, .accountMismatch, .preflightValidation: .stale
            }
        }
        if error is ConversationForkValidationError { return .invalidResult }
        if let protocolError = error as? LibreChatProtocolError {
            return switch protocolError {
            case .transport, .invalidResponse, .decoding, .serverNotReady:
                .deliveryUncertain
            case let .httpStatus(status, _, _) where (500..<600).contains(status):
                .deliveryUncertain
            default:
                .rejected
            }
        }
        return .rejected
    }
}

struct ConversationForkSheet: View {
    private enum SubmissionState: Equatable {
        case ready
        case submitting
        case failed(message: String, allowsRetry: Bool)
    }

    @Environment(\.dismiss) private var dismiss
    let selection: ConversationForkSelection
    let submit: @MainActor (ConversationForkSelection) async throws -> ConversationForkResult
    let completed: @MainActor (ConversationForkResult) -> Void
    @State private var submissionState: SubmissionState = .ready

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("Original conversation stays unchanged", systemImage: "checkmark.shield")
                    Label("Copies the selected path through this message", systemImage: "arrow.triangle.branch")
                    Label("Gives the new chat its own history", systemImage: "sparkles")
                } header: {
                    Text("Create branched chat")
                } footer: {
                    Text("To avoid creating duplicate chats, the app sends this request only once.")
                }

                switch submissionState {
                case .ready:
                    Section {
                        Button {
                            Task { await submitOnce() }
                        } label: {
                            Label("Create branched chat", systemImage: "arrow.triangle.branch")
                        }
                        .accessibilityHint("Creates one new conversation from the selected message path")
                        .accessibilityIdentifier("submit-conversation-fork")
                    }
                case .submitting:
                    Section {
                        HStack {
                            ProgressView()
                            Text("Creating chat…")
                        }
                        .accessibilityElement(children: .combine)
                    }
                case let .failed(message, allowsRetry):
                    Section {
                        Label("Branched chat not confirmed", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(message).foregroundStyle(.secondary)
                        if allowsRetry {
                            Button("Try again") { submissionState = .ready }
                                .accessibilityHint("Tries again. No new chat was made so far.")
                        }
                        Button("Close") { dismiss() }
                    }
                }
            }
            .navigationTitle("Branch in New Chat")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(submissionState == .submitting)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(submissionState == .submitting)
                }
            }
        }
        .accessibilityIdentifier("conversation-fork-sheet")
    }

    @MainActor
    private func submitOnce() async {
        guard submissionState == .ready else { return }
        submissionState = .submitting
        do {
            let result = try await submit(selection)
            completed(result)
            dismiss()
        } catch is CancellationError {
            submissionState = .failed(
                message: ConversationForkPresentationError.deliveryUncertain.localizedDescription,
                allowsRetry: false
            )
        } catch {
            let presentation = ConversationForkPresentationError.from(error)
            submissionState = .failed(
                message: presentation.localizedDescription,
                allowsRetry: presentation == .preflightUnavailable
            )
        }
    }
}
