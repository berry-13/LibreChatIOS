import Foundation
import LibreChatDomain
import LibreChatProtocol

/// A bounded handoff from app lifecycle recovery to the currently visible chat.
///
/// The repository has already reconciled these snapshots with the server. A
/// chat still verifies the profile, account, conversation, and exact handle
/// before reopening its own snapshot consumer.
struct GenerationRecoverySignal: Equatable, Sendable {
    let sequence: UInt64
    let profileID: ServerProfileID
    let accountID: AccountID
    let activeSnapshots: [GenerationSnapshot]
    let trigger: GenerationRecoveryTrigger

    init(
        sequence: UInt64,
        profileID: ServerProfileID,
        accountID: AccountID,
        activeSnapshots: [GenerationSnapshot],
        trigger: GenerationRecoveryTrigger = .foreground
    ) {
        self.sequence = sequence
        self.profileID = profileID
        self.accountID = accountID
        self.activeSnapshots = activeSnapshots
        self.trigger = trigger
    }
}
