import LibreChatDomain
import SwiftUI

/// Liquid-glass floating account button, anchored bottom-trailing on the
/// conversation list. Shows the account avatar when the server provides one
/// (monogram fallback) and opens Settings directly, the quick-destinations
/// dropdown (Agents, Projects, Files, Archived, Bookmarks) now lives under
/// Settings, alongside the session actions.
struct AccountFloatingButton: View {
    let appModel: AppModel
    let action: @MainActor () -> Void

    @Environment(\.fetchServerImage) private var fetchServerImage
    @State private var loadedAvatar: UIImage?

    var body: some View {
        Button(action: action) {
            accountIcon
                .frame(width: 48, height: 48)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .adaptiveInteractiveGlass(in: Circle())
        .accessibilityLabel("Account and settings")
        .accessibilityHint("Opens Settings.")
        .accessibilityIdentifier("account-menu-button")
        .task(id: appModel.user?.avatarURL) {
            guard let url = appModel.user?.avatarURL else {
                loadedAvatar = nil
                return
            }
            if let cached = ServerEntityImageStore.cachedImage(for: url) {
                loadedAvatar = cached
                return
            }
            let sessionGeneration = ServerEntityImageStore.currentSessionGeneration()
            guard let data = await fetchServerImage(url),
                  let decoded = ServerEntityImageStore.downsampledImage(from: data) else { return }
            ServerEntityImageStore.store(decoded, for: url, sessionGeneration: sessionGeneration)
            loadedAvatar = decoded
        }
    }

    @ViewBuilder
    private var accountIcon: some View {
        if let loadedAvatar {
            Image(uiImage: loadedAvatar)
                .resizable()
                .scaledToFill()
                .frame(width: 30, height: 30)
                .clipShape(Circle())
        } else {
            monogram
        }
    }

    /// LibreChat-web's default avatar: dicebear initials on its fixed
    /// 14-color palette, seeded by the account name.
    private var monogram: some View {
        InitialsAvatar(seed: appModel.user?.displayName ?? "", size: 30)
    }
}
