import Foundation

/// Where pull requests are looked up; one per deployment.
public enum PullRequestProvider: String, Codable, Hashable, Sendable {
    case github, gitlab, bitbucket

    public var name: String {
        switch self {
        case .github: "GitHub"
        case .gitlab: "GitLab"
        case .bitbucket: "Bitbucket"
        }
    }
}

/// The pull request a conversation's code workspace opened.
public struct ConversationPullRequest: Codable, Hashable, Sendable {
    public enum State: String, Codable, Hashable, Sendable { case open, closed, merged }
    public enum Mergeable: String, Codable, Hashable, Sendable { case clean, conflicting, unknown }
    public enum Checks: String, Codable, Hashable, Sendable { case passing, failing, running, none }

    public var number: Int
    public var title: String
    public var url: String
    /// Absent from a server that predates providers, which only knew GitHub.
    public var provider: PullRequestProvider?
    public var additions: Int
    public var deletions: Int
    public var state: State
    public var isDraft: Bool
    public var mergeable: Mergeable
    public var checks: Checks

    public init(
        number: Int,
        title: String,
        url: String,
        provider: PullRequestProvider? = nil,
        additions: Int = 0,
        deletions: Int = 0,
        state: State = .open,
        isDraft: Bool = false,
        mergeable: Mergeable = .unknown,
        checks: Checks = .none
    ) {
        self.number = number
        self.title = title
        self.url = url
        self.provider = provider
        self.additions = additions
        self.deletions = deletions
        self.state = state
        self.isDraft = isDraft
        self.mergeable = mergeable
        self.checks = checks
    }

    public var resolvedProvider: PullRequestProvider { provider ?? .github }

    /// "PR #7", or "MR !7" on GitLab.
    public var label: String {
        resolvedProvider == .gitlab ? "MR !\(number)" : "PR #\(number)"
    }

    /// "Pull request", or "Merge request" on GitLab.
    public var noun: String {
        resolvedProvider == .gitlab ? "Merge request" : "Pull request"
    }

    public var openLabel: String { "Open in \(resolvedProvider.name)" }

    /// The web's `presentPullRequest`: one place the state becomes icon, tone
    /// and badge, so every surface agrees.
    public var presentation: PullRequestPresentation {
        let checksTone: PullRequestPresentation.Tone = switch checks {
        case .passing: .success
        case .failing: .error
        case .running: .warning
        case .none: .neutral
        }
        let checksLabel = switch checks {
        case .passing: "Passing"
        case .failing: "Failing"
        case .running: "Running"
        case .none: "None"
        }
        let dot: PullRequestPresentation.Tone? = state == .open && checks != .none ? checksTone : nil
        switch (state, isDraft, mergeable) {
        case (.merged, _, _):
            return PullRequestPresentation(icon: .merged, iconTone: .merged, state: "Merged", stateTone: .merged, checks: checksLabel, checksTone: checksTone, dotTone: dot)
        case (.closed, _, _):
            return PullRequestPresentation(icon: .closed, iconTone: .neutral, state: "Closed", stateTone: .neutral, checks: checksLabel, checksTone: checksTone, dotTone: dot)
        case (.open, true, _):
            return PullRequestPresentation(icon: .draft, iconTone: .neutral, state: "Draft", stateTone: .neutral, checks: checksLabel, checksTone: checksTone, dotTone: dot)
        case (.open, false, .conflicting):
            return PullRequestPresentation(icon: .open, iconTone: .error, state: "Conflicts", stateTone: .error, checks: checksLabel, checksTone: checksTone, dotTone: dot)
        case (.open, false, _):
            return PullRequestPresentation(
                icon: .open,
                iconTone: mergeable == .clean ? .success : .neutral,
                state: "Open",
                stateTone: .success,
                checks: checksLabel,
                checksTone: checksTone,
                dotTone: dot
            )
        }
    }

    /// The web's `summarizePullRequest`: one sentence for everything the
    /// colors say.
    public var summary: String {
        let view = presentation
        return "\(noun) \(label): \(title), State: \(view.state), Checks: \(view.checks)"
    }

    /// The web's `pullRequestRefetchInterval` for the open conversation:
    /// faster while checks run or mergeability settles, none once nothing
    /// can change.
    public static func refreshInterval(for pullRequest: ConversationPullRequest?) -> Duration? {
        guard let pullRequest else { return .seconds(60) }
        if pullRequest.checks == .running { return .seconds(20) }
        if pullRequest.state != .open { return nil }
        return pullRequest.mergeable == .unknown ? .seconds(20) : .seconds(60)
    }
}

public struct PullRequestPresentation: Hashable, Sendable {
    public enum Icon: Hashable, Sendable { case open, draft, merged, closed }
    public enum Tone: Hashable, Sendable { case success, error, warning, neutral, merged }

    public var icon: Icon
    public var iconTone: Tone
    public var state: String
    public var stateTone: Tone
    public var checks: String
    public var checksTone: Tone
    /// The CI dot on the icon; nil when the repository reports no checks or
    /// the pull request is no longer open.
    public var dotTone: Tone?
}

/// `pullRequest` is nil when the conversation has none, which is not an error.
public struct ConversationPullRequestResponse: Codable, Hashable, Sendable {
    public var pullRequest: ConversationPullRequest?
}

/// Whether the signed-in user connected their own provider account for pull
/// request lookups.
public struct PullRequestConnection: Codable, Hashable, Sendable {
    /// Whether users can connect an account on this deployment at all.
    public var configured: Bool
    public var provider: PullRequestProvider?
    /// Can be true while `configured` is false: a grant made before the app
    /// was turned off can, and should, still be disconnected.
    public var connected: Bool

    public init(configured: Bool, provider: PullRequestProvider? = nil, connected: Bool) {
        self.configured = configured
        self.provider = provider
        self.connected = connected
    }

    /// A grant pull requests no longer use: it can only be disconnected.
    public var isUnused: Bool { connected && !configured }

    /// The web's `ConnectedAccounts` row is hidden unless there is a grant to
    /// remove or a provider to connect. Before the status loads, the startup
    /// config names the provider.
    public static func showsRow(status: PullRequestConnection?, advertised: PullRequestProvider?) -> Bool {
        if status?.connected == true { return true }
        guard let status else { return advertised != nil }
        return status.provider != nil && status.configured
    }
}

/// One batch answer per conversation: its pull request (nil when it has
/// none), or a stable failure code that leaves the row as it was.
public struct ConversationPullRequestBatch: Decodable, Sendable {
    public struct Entry: Decodable, Sendable {
        public struct Failure: Decodable, Sendable {
            public var code: String
            public init(code: String) { self.code = code }
        }
        public var conversationId: String
        public var pullRequest: ConversationPullRequest?
        public var error: Failure?

        private enum CodingKeys: String, CodingKey { case conversationId, pullRequest, error }

        /// One unreadable pull request fails only its own row.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            conversationId = try container.decode(String.self, forKey: .conversationId)
            error = try container.decodeIfPresent(Failure.self, forKey: .error)
            do {
                pullRequest = try container.decodeIfPresent(ConversationPullRequest.self, forKey: .pullRequest)
            } catch {
                pullRequest = nil
                self.error = Failure(code: "UNREADABLE")
            }
        }
    }

    public var results: [Entry]
}
