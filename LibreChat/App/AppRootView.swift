import DesignKit
import LibreChatDomain
import SwiftUI

/// De-duplicates accessibility announcements while still allowing the same
/// message to be announced again after the UI has cleared it. Keeping this as
/// a value type makes error-announcement behavior deterministic in tests.
struct AccessibilityAnnouncementState: Equatable {
    private(set) var lastMessage: String?

    mutating func announcement(for message: String?) -> String? {
        guard let message else {
            lastMessage = nil
            return nil
        }
        guard message != lastMessage else { return nil }
        lastMessage = message
        return message
    }
}

struct AppRootView: View {
    let model: AppModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    /// The degraded-storage notice is informational; once read, it stays out
    /// of the way for the rest of the session instead of occupying the top
    /// inset permanently.
    @State private var isCacheNoticeDismissed = false

    /// The signed-in screen has something to use, so the launch screen can go.
    @State private var isFirstScreenReady = false

    /// The account whose screen has been unlocked. It stays below the lock, so
    /// that everything is where it was afterwards.
    @State private var unlockedContent: String?

    @State private var pendingLink: UniversalChatLink?
    @Environment(\.openURL) private var openURL
    #if DEBUG
    @State private var previewWindow = String(UUID().uuidString.prefix(4))
    private var previewState: String {
        "\(scenePhase) \(isLocked ? "locked" : "open") all-locked \(model.isAppLocked) in-front \(model.activeSceneCount)"
    }
    #endif

    private var needsLinkDestination: Bool {
        guard pendingLink != nil, model.phase != .restoring,
              !isLocked, scenePhase == .active else { return false }
        return model.selectedServer.map { !UniversalChatLink.matches($0.baseURL) } ?? true
    }

    /// The lock screen is presented when the app-level lock has engaged, or,
    /// with the lock enabled, whenever THIS scene is not active: iOS snapshots
    /// a scene as soon as it resigns, even while a sibling window stays active
    /// and unlocked.
    private var isLocked: Bool {
        // The second step shows secret codes before the sign-in is done.
        (model.phase == .signedIn || model.pendingTwoFactorEnrollment != nil || model.pendingTwoFactorToken != nil)
            && (model.isAppLocked || (model.isAppLockEnabled && scenePhase != .active))
    }

    /// One launch screen covers every step up to the first usable screen. Below
    /// the lock too, so that it stands there when the lock goes.
    private var isOpening: Bool {
        switch model.phase {
        case .restoring: true
        case .signedIn: !isFirstScreenReady
        case .needsServer, .signedOut: false
        }
    }

    private struct Shown: Equatable {
        let content: String?
        let isLocked: Bool
    }

    private var contentID: String {
        "\(model.selectedServer?.id.rawValue ?? "")|"
            + "\(model.selectedServer?.accountIdentifier?.rawValue ?? "")|"
            + model.cacheEpoch.uuidString
    }

    @ViewBuilder private var signedInContent: some View {
        #if DEBUG
        if PreviewScreens.isRequested {
            PreviewScreens().accessibilityIdentifier("signed-in-root")
                .onAppear { isFirstScreenReady = true }
        } else if let audit = ParityAudit.current, let repository = model.repository {
            ParityPreview(audit: audit, model: model, repository: repository)
                .onAppear { isFirstScreenReady = true }
        } else {
            signedInRoot
        }
        #else
        signedInRoot
        #endif
    }

    private var signedInRoot: some View {
        SignedInRootView(appModel: model, pendingLink: $pendingLink) { isFirstScreenReady = true }
    }

    private var screen: some View {
        ZStack {
            AppBackground()

            switch model.phase {
            case .restoring:
                EmptyView()
            case .needsServer:
                ServerSetupView(model: model)
            case .signedOut:
                if model.pendingTwoFactorEnrollment != nil {
                    // Stays below the lock: codes shown once must not be lost.
                    TwoFactorEnrollmentView(model: model)
                        .accessibilityHidden(isLocked)
                } else {
                    LoginView(model: model)
                        .accessibilityHidden(isLocked)
                }
            case .signedIn:
                // The lock itself stands in a window of its own, `LockCover`.
                if !isLocked || unlockedContent == contentID {
                    signedInContent
                        .id(contentID)
                        // Below the lock nobody looks: nothing is marked as
                        // read, read aloud or asked for again and again.
                        .environment(\.scenePhase, isLocked ? .inactive : scenePhase)
                        .accessibilityHidden(isLocked)
                        // Entity images (agent avatars, spec icons) sit behind
                        // the server's secure image links and must ride the
                        // session's authenticated transport.
                        .environment(
                            \.fetchServerImage,
                            ServerImageFetchAction { url in
                                try? await model.imageData(at: url)
                            }
                        )
                }
            }
        }
    }

    @ViewBuilder private var topNotices: some View {
        if let repairNotice = model.cacheRepairNotice, !isCacheNoticeDismissed, !isLocked {
            CacheRepairNoticeView(message: repairNotice) {
                withAnimation(.easeIn(duration: 0.16)) {
                    isCacheNoticeDismissed = true
                }
            }
            .transition(.move(edge: .top).combined(with: .opacity))
        }
        if model.phase == .signedIn, !model.isOffline {
            ServerBannerInset(appModel: model, isHidden: isLocked)
        }
    }

    var body: some View {
        // The notices stand above the screen and not in its safe area: the
        // buttons at the top only follow the window and would lie over them.
        VStack(spacing: 0) {
            topNotices
            screen
        }
        .background { AppBackground() }
        .background { LockCover(model: model, isShown: isLocked) }
        #if DEBUG
        .onChange(of: previewState, initial: true) { _, state in
            guard ProcessInfo.processInfo.environment["PREVIEW_WINDOWS"] != nil else { return }
            let url = URL(fileURLWithPath: "/tmp/preview-windows.txt")
            let earlier = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            try? (earlier + "\(previewWindow) \(state)\n").write(to: url, atomically: true, encoding: .utf8)
        }
        #endif
        .task {
            await model.restoreIfNeeded()
        }
        .onChange(of: isLocked && scenePhase == .active, initial: true) { _, isAtTheLock in
            if isAtTheLock { Task { await model.askToUnlock() } }
        }
        .onOpenURL { url in
            if let link = UniversalChatLink(url) { pendingLink = link }
        }
        .alert("Open link from chat.berry13.com?", isPresented: Binding(
            get: { needsLinkDestination }, set: { _ in }
        )) {
            if let profile = model.profiles.first(where: { UniversalChatLink.matches($0.baseURL) }) {
                Button("Switch to chat.berry13.com") {
                    Task { await model.select(profile: profile) }
                }
            }
            Button("Open in browser") {
                if let url = pendingLink?.url {
                    pendingLink = nil
                    openURL(url)
                }
            }
            Button("Cancel", role: .cancel) { pendingLink = nil }
        }
        .sheet(item: pendingTermsBinding) { terms in
            TermsAcceptanceView(model: model, terms: terms)
                .interactiveDismissDisabled()
        }
        .animation(reduceMotion ? nil : .smooth, value: model.phase)
        .animation(reduceMotion ? nil : .smooth, value: isCacheNoticeDismissed)
        // What is still being built below can neither be seen, read nor tapped.
        .allowsHitTesting(!isOpening)
        .accessibilityHidden(isOpening)
        .overlay {
            // The mark is gone before the chat shows, so they never overlap.
            ZStack {
                if isOpening {
                    AppBackground()
                        .transition(.opacity.animation(reduceMotion ? nil : .easeInOut(duration: 0.2)))
                    LaunchLoadingView()
                        // Without it the background covers the mark while both leave.
                        .zIndex(1)
                        .transition(.opacity.animation(reduceMotion ? nil : .easeOut(duration: 0.1)))
                }
            }
            .allowsHitTesting(false)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isOpening)
        .onChange(of: Shown(content: model.phase == .signedIn ? contentID : nil, isLocked: isLocked), initial: true) { old, new in
            if old.content != new.content {
                isFirstScreenReady = false
                unlockedContent = nil
            }
            if !new.isLocked { unlockedContent = new.content }
        }
    }

    private var pendingTermsBinding: Binding<PublicTermsOfService?> {
        Binding(
            get: { isLocked ? nil : model.pendingTerms },
            set: { _ in }
        )
    }
}

private struct CacheRepairNoticeView: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 7)
        .background(.fill.tertiary, in: Capsule())
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Offline storage unavailable")
        .accessibilityValue(message)
        .accessibilityHint("Dismissible for this session.")
        .accessibilityIdentifier("cache-repair-notice")
    }
}

private struct TermsAcceptanceView: View {
    let model: AppModel
    let terms: PublicTermsOfService

    @State private var isAccepting = false
    @State private var isDeclining = false
    @State private var errorMessage: String?
    @State private var actionTask: Task<Void, Never>?
    @State private var errorAnnouncementState = AccessibilityAnnouncementState()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if terms.content.isEmpty {
                            Text("Review this server’s terms before continuing.")
                                .foregroundStyle(.secondary)
                        } else {
                            Text(terms.content)
                                .textSelection(.enabled)
                        }

                        if let externalURL = terms.externalURL {
                            Link("Open full terms", destination: externalURL)
                        }

                        if let errorMessage {
                            ProblemLabel(errorMessage)
                                .font(.footnote)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(22)
                    .frame(maxWidth: 720, alignment: .leading)
                }

                Divider()

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        declineButton
                        acceptButton
                    }
                    VStack(spacing: 12) {
                        acceptButton
                        declineButton
                    }
                }
                .padding(18)
            }
            .navigationTitle(termsTitle)
            .navigationBarTitleDisplayMode(.inline)
            .onDisappear {
                actionTask?.cancel()
                actionTask = nil
                isAccepting = false
                isDeclining = false
            }
        }
        .presentationDetents([.large])
        .onChange(of: errorMessage) { _, message in
            if let announcement = errorAnnouncementState.announcement(for: message) {
                UIAccessibility.post(notification: .announcement, argument: announcement)
            }
        }
    }

    private var declineButton: some View {
        Button("Decline", role: .destructive) {
            decline()
        }
        .frame(maxWidth: .infinity)
        .disabled(isAccepting || isDeclining)
    }

    private var acceptButton: some View {
        Button {
            accept()
        } label: {
            HStack {
                if isAccepting { ProgressView() }
                Text(isAccepting ? "Accepting…" : "Accept")
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.main)
        .disabled(isAccepting || isDeclining)
    }

    private var termsTitle: String {
        guard let title = terms.title?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return "Terms and conditions" }
        return title
    }

    private func accept() {
        guard actionTask == nil else { return }
        isAccepting = true
        errorMessage = nil
        actionTask = Task {
            defer {
                isAccepting = false
                actionTask = nil
            }
            do {
                try await model.acceptPendingTerms()
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.userFacingMessage
            }
        }
    }

    private func decline() {
        guard actionTask == nil else { return }
        isDeclining = true
        errorMessage = nil
        actionTask = Task {
            defer {
                isDeclining = false
                actionTask = nil
            }
            await model.declinePendingTerms()
        }
    }
}
