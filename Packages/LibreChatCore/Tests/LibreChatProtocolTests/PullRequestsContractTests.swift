import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

/// The web's pull request header: when it asks, how it presents the state,
/// and how often it refreshes.
struct PullRequestsContractTests {
    @Test func lookUpPresentationAndRefreshMatchTheWeb() throws {
        let json = #"{"conversationId": "c1", "title": "Fix", "codeEnvironmentMode": "attached"}"#
        let code = try JSONDecoder().decode(LibreChatConversationDTO.self, from: Data(json.utf8)).domainModel()
        let plain = try JSONDecoder().decode(LibreChatConversationDTO.self, from: Data(#"{"conversationId": "c2"}"#.utf8)).domainModel()
        var startup = StartupConfigDTO()
        startup.pullRequestsEnabled = true
        #expect(LibreChatPullRequestsAPI.shouldLookUp(startup: startup, conversation: code))
        #expect(!LibreChatPullRequestsAPI.shouldLookUp(startup: startup, conversation: plain))
        #expect(!LibreChatPullRequestsAPI.shouldLookUp(startup: StartupConfigDTO(), conversation: code))

        var pr = ConversationPullRequest(number: 7, title: "Fix", url: "https://x.test/7", mergeable: .conflicting, checks: .running)
        #expect(pr.presentation.state == "Conflicts" && pr.presentation.dotTone == .warning)
        #expect(pr.summary == "Pull request PR #7: Fix, State: Conflicts, Checks: Running")
        #expect(ConversationPullRequest.refreshInterval(for: pr) == .seconds(20))
        pr.provider = .gitlab
        pr.state = .merged
        pr.checks = .passing
        #expect(pr.label == "MR !7" && pr.presentation.state == "Merged" && pr.presentation.dotTone == nil)
        // Nothing can change on a merged pull request with settled checks.
        #expect(ConversationPullRequest.refreshInterval(for: pr) == nil)
    }

    @Test func connectedAccountRowFollowsTheWeb() throws {
        let unused = try JSONDecoder().decode(
            PullRequestConnection.self,
            from: Data(#"{"configured": false, "provider": "github", "connected": true}"#.utf8)
        )
        // A grant whose app was turned off stays removable.
        #expect(unused.isUnused && PullRequestConnection.showsRow(status: unused, advertised: nil))
        #expect(!PullRequestConnection.showsRow(status: PullRequestConnection(configured: false, connected: false), advertised: .github))
        #expect(PullRequestConnection.showsRow(status: nil, advertised: .gitlab))
    }

    @Test func sidebarBatchFollowsTheWeb() throws {
        func conversation(_ json: String) throws -> Conversation {
            try JSONDecoder().decode(LibreChatConversationDTO.self, from: Data(json.utf8)).domainModel()
        }
        var startup = StartupConfigDTO()
        startup.pullRequestsEnabled = true
        let legacy = try conversation(#"{"conversationId": "a"}"#)
        let listedPlain = try conversation(#"{"conversationId": "b", "codeDecisionListed": true}"#)
        // The batch route is newer than the flag.
        #expect(!LibreChatPullRequestsAPI.shouldLookUpRow(startup: startup, conversation: legacy))
        startup.pullRequestsBatchVersion = 1
        // A row from a replica that predates the decision keeps asking; a listed plain chat does not.
        #expect(LibreChatPullRequestsAPI.shouldLookUpRow(startup: startup, conversation: legacy))
        #expect(!LibreChatPullRequestsAPI.shouldLookUpRow(startup: startup, conversation: listedPlain))

        let json = #"{"results": [{"conversationId": "a", "pullRequest": {"state": "reopened"}}, {"conversationId": "b", "error": {"code": "RATE_LIMITED"}}, {"conversationId": "c", "pullRequest": null}]}"#
        let batch = try JSONDecoder().decode(ConversationPullRequestBatch.self, from: Data(json.utf8))
        #expect(batch.results.map(\.error?.code) == ["UNREADABLE", "RATE_LIMITED", nil])
    }
}
