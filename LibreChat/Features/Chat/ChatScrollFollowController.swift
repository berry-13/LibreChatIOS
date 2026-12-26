import DesignKit
import LibreChatDomain
import SwiftUI
import UIKit

/// Owns the scroll-follow policy off the view's observation graph. Scroll
/// geometry callbacks fire at frame rate; `ChatScrollFollowState` is a plain
/// value so mutating it through this controller never invalidates the view.
/// Only a genuine flip of "following bottom" is surfaced, through
/// `onFollowStateChanged`, for UI that must react (the jump-to-latest button).
@MainActor
final class ChatScrollFollowController {
    private(set) var state = ChatScrollFollowState()
    var onFollowStateChanged: ((Bool) -> Void)?
    private var lastReportedFollowing: Bool
    private var heldFocus: UInt64?

    init() {
        lastReportedFollowing = state.isFollowingBottom
    }

    var shouldFollowContent: Bool {
        state.shouldFollowContent
    }

    func beginUserInteraction() {
        mutate { $0.beginUserInteraction() }
    }

    func endUserInteraction() {
        mutate { $0.endUserInteraction() }
    }

    func requestFollowBottom() {
        mutate { $0.requestFollowBottom() }
    }

    func suspendFollowing() {
        mutate { $0.suspendFollowing() }
    }

    /// The chat opens at a message. Holds until a newer request comes, or the
    /// person scrolls or picks another version of a reply.
    func holdFocus(_ sequence: UInt64) {
        heldFocus = sequence
        suspendFollowing()
    }

    func isHoldingFocus(_ sequence: UInt64) -> Bool {
        heldFocus == sequence && state.isHoldingFocus
    }

    /// The chat has already opened there, or the person went somewhere else.
    func hasLeftFocus(_ sequence: UInt64) -> Bool {
        heldFocus == sequence && !state.isHoldingFocus
    }

    func releaseFocus() {
        mutate { $0.releaseFocus() }
    }

    func updateViewportHeight(_ height: CGFloat) {
        mutate { $0.updateViewportHeight(height) }
    }

    func updateBottomOffset(_ offset: CGFloat) {
        mutate { $0.updateBottomOffset(offset) }
    }

    func updateDistanceFromBottom(_ distance: CGFloat) {
        mutate { $0.updateDistanceFromBottom(distance) }
    }

    private func mutate(_ change: (inout ChatScrollFollowState) -> Void) {
        change(&state)
        if state.isFollowingBottom != lastReportedFollowing {
            lastReportedFollowing = state.isFollowingBottom
            onFollowStateChanged?(state.isFollowingBottom)
        }
    }
}
