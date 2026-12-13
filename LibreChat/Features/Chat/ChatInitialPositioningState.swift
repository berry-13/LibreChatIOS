import DesignKit
import LibreChatDomain
import SwiftUI

/// Pure follow/suspend policy for a streaming chat scroll view.
///
/// Automatic content growth gets a generous tolerance so a newly wrapped line
/// does not detach the view. Once the user interacts, following stops
/// immediately and resumes only when they deliberately return to the bottom.
struct ChatInitialPositioningState: Equatable {
    private(set) var hasPositioned = false

    mutating func beginInitialPositioningIfNeeded() -> Bool {
        guard !hasPositioned else { return false }
        hasPositioned = true
        return true
    }

    mutating func recordExplicitFocus() {
        hasPositioned = true
    }
}
