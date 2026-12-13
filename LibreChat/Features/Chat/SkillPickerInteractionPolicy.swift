import DesignKit
import LibreChatDomain
import SwiftUI

struct SkillPickerInteractionPolicy {
    static func canToggle(
        isSelected: Bool,
        isSelectable: Bool,
        isAtLimit: Bool
    ) -> Bool {
        isSelected || (isSelectable && !isAtLimit)
    }
}
