import LibreChatDomain
import LibreChatProtocol
import SwiftUI

/// The open conversation's pull request, polled as the web's header query
/// polls it: only for a code conversation on a deployment that advertises
/// pull requests, only while the app is active, faster while something can
/// still change, and not at all once nothing can.
@Observable
@MainActor
final class ConversationPullRequestModel {
    private(set) var pullRequest: ConversationPullRequest?
    private(set) var refreshFailed = false
    private var conversationID: ConversationID?

    func poll(
        repository: LibreChatRepository,
        conversation: LibreChatDomain.Conversation,
        isActive: Bool,
        onUnauthorized: @escaping @MainActor () async -> Void
    ) async {
        if conversationID != conversation.id {
            conversationID = conversation.id
            pullRequest = nil
            refreshFailed = false
        }
        guard isActive else { return }
        guard await repository.pullRequestLookupEnabled(for: conversation) else {
            pullRequest = nil
            return
        }
        while !Task.isCancelled {
            guard await refresh(repository: repository, conversationID: conversation.id, onUnauthorized: onUnauthorized),
                  let interval = ConversationPullRequest.refreshInterval(for: pullRequest) else { return }
            try? await Task.sleep(for: interval)
        }
    }

    /// One lookup. A failure keeps the last known pull request with a way to
    /// retry, as the web's card does. False when polling should stop.
    @discardableResult
    func refresh(
        repository: LibreChatRepository,
        conversationID: ConversationID,
        onUnauthorized: @escaping @MainActor () async -> Void
    ) async -> Bool {
        do {
            let result = try await repository.conversationPullRequest(conversationID: conversationID)
            guard self.conversationID == conversationID else { return false }
            pullRequest = result
            refreshFailed = false
        } catch is CancellationError {
            return false
        } catch {
            if error.isUnauthorized {
                await onUnauthorized()
                return false
            }
            refreshFailed = true
        }
        return true
    }
}

struct PullRequestIcon: View {
    let presentation: PullRequestPresentation

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(presentation.iconTone.color)
            .overlay(alignment: .bottomTrailing) {
                if let dot = presentation.dotTone {
                    Circle()
                        .fill(dot.color)
                        .frame(width: 7, height: 7)
                        .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 1.5))
                        .offset(x: 2, y: 2)
                }
            }
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch presentation.icon {
        case .open, .draft: "arrow.triangle.pull"
        case .merged: "arrow.triangle.merge"
        case .closed: "xmark.circle"
        }
    }
}

extension PullRequestPresentation.Tone {
    var color: Color {
        switch self {
        case .success: .green
        case .error: .red
        case .warning: .orange
        case .neutral: .secondary
        case .merged: .purple
        }
    }
}

/// The web's pull request card, in a sheet: the small-screen header reaches
/// it from the overflow menu the same way.
struct PullRequestSheet: View {
    let model: ConversationPullRequestModel
    let retry: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            Group {
                if let pullRequest = model.pullRequest {
                    card(pullRequest)
                } else {
                    ContentUnavailableView("No pull request", systemImage: "arrow.triangle.pull")
                }
            }
            .navigationTitle(model.pullRequest?.noun ?? "Pull request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func card(_ pullRequest: ConversationPullRequest) -> some View {
        let view = pullRequest.presentation
        return List {
            Section {
                HStack(spacing: 8) {
                    PullRequestIcon(presentation: view)
                    Text(pullRequest.label).font(.subheadline.weight(.medium))
                    Spacer()
                    Text("+\(pullRequest.additions)")
                        .foregroundStyle(.green)
                        .accessibilityLabel("\(pullRequest.additions) lines added")
                    Text("-\(pullRequest.deletions)")
                        .foregroundStyle(.red)
                        .accessibilityLabel("\(pullRequest.deletions) lines removed")
                }
                .font(.caption.weight(.medium))
                Text(pullRequest.title).font(.body)
                HStack(spacing: 8) {
                    badge("State: \(view.state)", tone: view.stateTone)
                    badge("Checks: \(view.checks)", tone: view.checksTone)
                }
            }
            if let url = URL(string: pullRequest.url), url.scheme == "https" {
                Section {
                    Button(pullRequest.openLabel, systemImage: "arrow.up.right.square") { openURL(url) }
                }
            }
            if model.refreshFailed {
                Section {
                    HStack {
                        Label("Couldn't refresh the pull request", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .font(.footnote)
                        Spacer()
                        Button("Try again") { Task { await retry() } }.buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    private func badge(_ text: String, tone: PullRequestPresentation.Tone) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(tone.color)
            .background(tone.color.opacity(0.14), in: Capsule())
    }
}
