import DesignKit
import LibreChatDomain
import SwiftUI

/// Identity for the pending-action editor. The full authoritative payload is
/// part of identity so a reused action ID cannot retain stale @State, while an
/// unchanged action preserves the user's in-progress selections.
struct PendingInteractionIdentity: Hashable {
    let handle: GenerationHandle
    let interaction: PendingInteraction
}
