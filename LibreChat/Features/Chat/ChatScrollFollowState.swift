import DesignKit
import LibreChatDomain
import SwiftUI
import UIKit

struct ChatScrollFollowState: Equatable {
    private static let automaticTolerance: CGFloat = 96
    private static let userResumeTolerance: CGFloat = 12

    private(set) var isFollowingBottom = true
    private(set) var isUserInteracting = false
    private var isExternalFocusSuspended = false
    private var viewportHeight: CGFloat = 0
    private var bottomOffset: CGFloat = 0

    var shouldFollowContent: Bool {
        isFollowingBottom && !isUserInteracting
    }

    /// So far that messages on the way there may never have been drawn.
    var isFarFromBottom: Bool {
        viewportHeight > 0 && distanceFromBottom > viewportHeight * 3
    }

    mutating func updateViewportHeight(_ height: CGFloat) {
        viewportHeight = height
        reconcileGeometry()
    }

    mutating func updateBottomOffset(_ offset: CGFloat) {
        bottomOffset = offset
        reconcileGeometry()
    }

    mutating func updateDistanceFromBottom(_ distance: CGFloat) {
        bottomOffset = viewportHeight + max(0, distance)
        reconcileGeometry()
    }

    mutating func beginUserInteraction() {
        isExternalFocusSuspended = false
        isUserInteracting = true
        isFollowingBottom = false
    }

    mutating func endUserInteraction() {
        guard isUserInteracting else { return }
        isUserInteracting = false
        isFollowingBottom = distanceFromBottom <= Self.userResumeTolerance
    }

    mutating func requestFollowBottom() {
        isExternalFocusSuspended = false
        isUserInteracting = false
        isFollowingBottom = true
    }

    mutating func suspendFollowing() {
        isExternalFocusSuspended = true
        isUserInteracting = false
        isFollowingBottom = false
    }

    /// Nobody has scrolled since the chat opened at a message.
    var isHoldingFocus: Bool { isExternalFocusSuspended }

    /// The chat has opened there. From now on its end counts again.
    mutating func releaseFocus() {
        isExternalFocusSuspended = false
        reconcileGeometry()
    }

    private var distanceFromBottom: CGFloat {
        max(0, bottomOffset - viewportHeight)
    }

    private mutating func reconcileGeometry() {
        guard viewportHeight > 0,
              !isUserInteracting,
              !isExternalFocusSuspended else { return }
        if isFollowingBottom {
            isFollowingBottom = distanceFromBottom <= Self.automaticTolerance
        } else if distanceFromBottom <= Self.userResumeTolerance {
            isFollowingBottom = true
        }
    }
}
