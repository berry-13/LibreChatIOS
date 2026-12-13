import DesignKit
import LibreChatDomain
import SwiftUI

/// Selection payload for saving the current canvas setup as a preset.
struct ChatPresetCreationSelection: Identifiable {
    let id = UUID()
    let target: ChatTargetOption
}
