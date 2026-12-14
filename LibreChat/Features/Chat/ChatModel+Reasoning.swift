import Foundation
import LibreChatDomain
import LibreChatProtocol

extension ChatModel {
    /// The level the next turn runs at, as the composer names it: this turn's
    /// pick, else the level the branch last ran at, else the model's default.
    var displayedReasoning: ReasoningOverride? {
        guard let setting = thinkingSetting else { return nil }
        if let pendingReasoning, setting.supports(pendingReasoning) { return pendingReasoning }
        if let branchReasoning, setting.supports(branchReasoning) { return branchReasoning }
        return setting.defaultOverride
    }

    /// The server's rule for a turn without its own pick: the override on the
    /// nearest user message at or above the branch tail.
    var branchReasoning: ReasoningOverride? {
        let byID = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var visited = Set<MessageID>()
        var current = selectedBranchTail
        while let message = current, visited.insert(message.id).inserted {
            if case .user = message.author, let override = message.reasoningOverride {
                return override
            }
            current = message.parentMessageID.flatMap { byID[$0] }
        }
        return nil
    }

    /// The target the thinking control belongs to. The branch pointer moves
    /// with every completed turn and has no bearing on the model's levels.
    var thinkingTarget: ConversationTarget? {
        conversation.target.map { target in
            var target = target
            target.parentMessageID = nil
            return target
        }
    }

    /// Re-resolves the thinking control for the chat's current target. A pick
    /// made for another target is dropped, as the web composer drops it.
    func loadThinkingSetting() async {
        let target = thinkingTarget
        if target != thinkingSettingTarget {
            // The old target's control must not stay usable while the new
            // one resolves.
            pendingReasoning = nil
            thinkingSetting = nil
            thinkingSettingTarget = nil
        }
        guard let target, !target.endpoint.isEmpty else {
            thinkingSetting = nil
            thinkingSettingTarget = nil
            return
        }
        do {
            let setting = try await repository.thinkingSetting(for: target)
            guard thinkingTarget == target else { return }
            thinkingSetting = setting
            thinkingSettingTarget = target
            if let pendingReasoning, setting?.supports(pendingReasoning) != true {
                self.pendingReasoning = nil
            }
        } catch {
            guard thinkingTarget == target else { return }
            thinkingSetting = nil
            thinkingSettingTarget = target
            if error.isUnauthorized { await onUnauthorized() }
        }
    }
}
