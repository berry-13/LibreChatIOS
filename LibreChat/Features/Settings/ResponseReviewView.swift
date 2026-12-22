import LibreChatDomain
import LibreChatProtocol
import SwiftUI

struct ResponseReviewView: View {
    let owner: ReviewOwner
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void
    @State private var input = ""

    var body: some View {
        Form {
            Section {
                TextField("Review link or response ID", text: $input, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
            } footer: {
                Text("Use the review link from a background response on this server.")
            }
            if let id = ResponseReview.identifier(input, server: owner.server) {
                NavigationLink("Review response") {
                    ReviewDetails(id: id, parent: self).id(id)
                }
            } else if !input.isEmpty {
                Text("Enter a response ID or a review link for this server.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Response review")
    }
}

private struct ReviewDetails: View {
    let id: String
    let parent: ResponseReviewView
    @Environment(\.scenePhase) private var phase
    @State private var review: ResponseReview?
    @State private var failed = false
    @State private var busy = false
    @State private var confirmCancel = false
    @State private var notice: String?
    @State private var submitted: String?
    @State private var operation = UUID()
    @State private var submission: Submission?

    private struct Submission {
        let snapshot: ResponseReview
        let cancel: Bool
        var decisions: [ToolApprovalResolution]?
        var answer: String?
        var answers: [String: String]?
    }

    var body: some View {
        Form {
            Section {
                Text(id).font(.footnote).textSelection(.enabled)
                if let review {
                    Text(review.status.replacingOccurrences(of: "_", with: " ").capitalized)
                }
                if let notice { Text(notice) }
                if failed { Text("Couldn’t load the current response. Check your access and try again.") }
                if busy { ProgressView("Checking response") }
                Button("Check status", systemImage: "arrow.clockwise") { start(nil) }
            }
            if let review, review.running, !failed {
                if review.recovery != nil {
                    Text("Execution state is unavailable. Check again before deciding whether to stop.")
                } else {
                    if review.needsSignIn {
                        let url = parent.owner.server.appending(path: "responses").appending(component: id)
                            .appending(path: "review")
                        Link("Complete sign-in on the web", destination: url)
                    }
                    if review.pendingAction != nil {
                        TimelineView(.periodic(from: .now, by: 1)) { timeline in
                            action(review, now: timeline.date)
                        }
                    }
                }
                Button("Cancel response", role: .destructive) { confirmCancel = true }
            }
        }
        .navigationTitle("Background response")
        .disabled(busy || phase != .active)
        .confirmationDialog("Cancel this response?", isPresented: $confirmCancel, titleVisibility: .visible) {
            if let review {
                Button("Cancel response", role: .destructive) {
                    start(Submission(snapshot: review, cancel: true))
                }
            }
        }
        .onChange(of: phase) { _, value in
            if value == .active && !busy { start(nil) }
        }
        .task(id: operation) { await perform() }
    }

    @ViewBuilder
    private func action(_ review: ResponseReview, now: Date) -> some View {
        if let interaction = review.interaction(now: now) {
            if let saved = review.pendingDecision {
                Text("The server has a saved decision.")
                if let data = try? JSONEncoder().encode(saved.decision) {
                    Text(String(decoding: data, as: UTF8.self)).font(.footnote.monospaced())
                }
                if saved.decision["actionId"]?.stringValue == review.actionID, submitted != review.actionID {
                    Button("Retry saved decision") { start(Submission(snapshot: review, cancel: false)) }
                }
            } else if submitted == review.actionID {
                Text("Check status for the result of your decision.")
            } else {
                PendingInteractionView(interaction: interaction, isResponding: busy) { decisions, answer, answers in
                    guard decisions != nil || answer != nil || answers != nil else { start(nil); return }
                    start(Submission(snapshot: review, cancel: false, decisions: decisions,
                                     answer: answer, answers: answers))
                }
                .id(review.actionID)
            }
        } else {
            Text("This action expired or is unavailable. Check status for updates.")
        }
    }

    private func start(_ request: Submission?) {
        guard !busy else { return }
        busy = true
        submission = request
        operation = UUID()
    }

    private func perform() async {
        busy = true
        failed = false
        let request = submission
        submission = nil
        defer { busy = false }
        if let request {
            do {
                try await parent.repository.submitReview(request.snapshot, owner: parent.owner, cancel: request.cancel,
                    resolutions: request.decisions, answer: request.answer, answers: request.answers)
                if !request.cancel { submitted = request.snapshot.actionID }
                notice = request.cancel ? "Cancellation requested." : "Decision submitted."
            } catch {
                if Task.isCancelled { return }
                if error.isUnauthorized { await parent.onUnauthorized(); return }
                notice = "Couldn’t confirm the request. Check the latest status before trying again."
            }
        }
        do {
            review = try await parent.repository.review(id, owner: parent.owner)
        } catch {
            if Task.isCancelled { return }
            review = nil
            failed = true
            if error.isUnauthorized { await parent.onUnauthorized() }
        }
    }
}
