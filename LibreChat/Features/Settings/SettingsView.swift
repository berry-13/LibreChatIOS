import LibreChatDomain
import LibreChatProtocol
import PhotosUI
import SwiftUI
import UIKit

struct SettingsView: View {
    let appModel: AppModel
    /// The signed-in conversation list, when Settings is presented from the
    /// sidebar surface. Powers the Agents page's ability to start chats.
    var conversationListModel: ConversationListModel? = nil
    /// Opens a conversation in the main surface (used by the Agents,
    /// Projects, Archived, and Bookmarks pages) and closes Settings.
    var openConversation: ((LibreChatDomain.Conversation) -> Void)? = nil
    /// Pulls a conversation into the sidebar list without navigating to it
    /// (used when an archived chat is unarchived from Settings).
    var includeConversation: ((LibreChatDomain.Conversation) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @AppStorage(Haptics.isEnabledKey) private var hapticsEnabled = true
    @State private var appLockProblem: String?
    @State private var insightsAvailable = false

    var body: some View {
        NavigationStack {
            Form {
                if appModel.authenticatedServerPolicyUnavailable {
                    Section {
                        Label(
                            "Some features are hidden because they could not be loaded.",
                            systemImage: "exclamationmark.shield"
                        )
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)

                        Button("Try again", systemImage: "arrow.clockwise") {
                            Task { await appModel.refreshAuthenticatedServerPolicy() }
                        }
                        .disabled(appModel.isRefreshingServerPolicy)
                        .accessibilityHint(
                            "Reloads account-specific feature and permission settings without signing out."
                        )
                        .accessibilityIdentifier("retry-authenticated-server-policy")
                    }
                }

                if appModel.user != nil {
                    Section {
                        NavigationLink {
                            AccountProfileView(appModel: appModel)
                        } label: {
                            SettingsAccountRow(appModel: appModel)
                        }
                        .accessibilityIdentifier("settings-account")
                        .accessibilityHint(
                            "Review the current LibreChat account, change its profile image, or delete it when the server permits."
                        )
                        NavigationLink {
                            SecuritySettingsPage(appModel: appModel)
                        } label: {
                            Label("Sign-in and security", systemImage: "lock.shield")
                        }
                        .accessibilityHint(
                            "Two-factor authentication controls for this account."
                        )
                        if let balance = appModel.balanceConfiguration, !appModel.isOffline {
                            NavigationLink {
                                BalanceSettingsPage(appModel: appModel, configuration: balance)
                            } label: {
                                Label("Balance", systemImage: "gauge.with.dots.needle.33percent")
                            }
                            .accessibilityHint("Credits remaining and the next refill.")
                        }
                    }
                }

                Section {
                    Toggle("Require device authentication", isOn: appLockBinding)
                    if let appLockProblem {
                        ProblemLabel(appLockProblem)
                            .font(.footnote)
                    }
                    Toggle("Haptic feedback", isOn: $hapticsEnabled)
                        .accessibilityHint("Vibrates when you send or stop, and when a reply is done.")
                        .accessibilityIdentifier("settings-haptics")
                } header: {
                    Text("Privacy & device")
                } footer: {
                    if appLockProblem == nil {
                        Text("Face ID, Touch ID, or the device passcode protects local app access. Server authentication remains separate.")
                    }
                }

                chatsSection

                moreSection

                Section {
                    Button("Sign out", role: .destructive) {
                        Task { await appModel.signOut() }
                    }
                    .disabled(appModel.phase != .signedIn)
                    .accessibilityIdentifier("settings-sign-out")
                }
            }
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onChange(of: appModel.phase) { _, phase in
            if phase != .signedIn { dismiss() }
        }
        .task(id: SettingsPolicyKey(appModel: appModel)) {
            insightsAvailable = false
            guard !appModel.isRefreshingServerPolicy else { return }
            let available = await appModel.repository?.insightsAvailable() ?? false
            if !Task.isCancelled { insightsAvailable = available }
        }
    }

    @ViewBuilder
    private var chatsSection: some View {
        if let repository = appModel.repository {
            Section("Chats") {
                if appModel.canBrowseAgents, let listModel = conversationListModel {
                    NavigationLink {
                        AgentsView(
                            appModel: appModel,
                            repository: repository,
                            conversationListModel: listModel,
                            openConversation: { conversation in
                                openConversation?(conversation)
                                dismiss()
                            }
                        )
                    } label: {
                        Label("Agents", systemImage: "person.crop.circle")
                    }
                    .accessibilityHint("Browse saved agents and start chats with them.")
                }

                NavigationLink {
                    ProjectsView(appModel: appModel, repository: repository) { conversation in
                        openConversation?(conversation)
                        dismiss()
                    }
                } label: {
                    Label("Projects", systemImage: "folder")
                }
                .disabled(appModel.isOffline || !appModel.canUseProjects)

                NavigationLink {
                    FileLibraryView(appModel: appModel, repository: repository)
                } label: {
                    Label("Files", systemImage: "doc.on.doc")
                }
                .disabled(appModel.isOffline)
                .accessibilityHint("Opens the live file catalog for this LibreChat account.")

                if appModel.canUseBookmarks {
                    NavigationLink {
                        BookmarksView(
                            repository: repository,
                            isOffline: { appModel.isOffline },
                            onUnauthorized: appModel.expireSessionCallback(),
                            onSelectConversation: { conversation in
                                openConversation?(conversation)
                                dismiss()
                            }
                        )
                    } label: {
                        Label("Bookmarks", systemImage: "bookmark")
                    }
                }
            }
        }
    }

    private var moreSection: some View {
        Section("Workspace & data") {
            NavigationLink {
                DataControlsSettingsPage(
                    appModel: appModel,
                    conversationListModel: conversationListModel,
                    openConversation: openConversation,
                    includeConversation: includeConversation,
                    dismissSheet: { dismiss() }
                )
            } label: {
                if appModel.cacheRepairNotice != nil {
                    LabeledContent {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityLabel("Storage health notice")
                    } label: {
                        Label("Data controls", systemImage: "externaldrive")
                    }
                } else {
                    Label("Data controls", systemImage: "externaldrive")
                }
            }
            .accessibilityIdentifier("settings-data-controls")
            .accessibilityHint("Archived chats, import, bulk chat actions, and local data on this device.")

            if let repository = appModel.repository {
                NavigationLink {
                    ModelsAndAISettingsPage(appModel: appModel, repository: repository)
                } label: {
                    Label("Models & AI", systemImage: "slider.horizontal.3")
                }
                .accessibilityIdentifier("settings-models-ai")
                .accessibilityHint("Memory, skills, provider credentials, MCP connections, and code environments.")

                if appModel.selectedServer != nil, appModel.user != nil {
                    NavigationLink {
                        AutomationsSettingsPage(
                            appModel: appModel,
                            repository: repository,
                            openConversation: openConversation,
                            dismissSheet: { dismiss() }
                        )
                    } label: {
                        Label("Automations", systemImage: "bolt.horizontal.circle")
                    }
                    .disabled(appModel.isOffline)
                    .accessibilityIdentifier("settings-automations")
                    .accessibilityHint("Response review, agent events, event connections, and schedules.")

                    NavigationLink {
                        IntegrationsSettingsPage(appModel: appModel, repository: repository)
                    } label: {
                        Label("Integrations", systemImage: "point.3.connected.trianglepath.dotted")
                    }
                    .disabled(appModel.isOffline)
                    .accessibilityIdentifier("settings-integrations")
                    .accessibilityHint("Connected chat services and observability integrations.")
                }

                if insightsAvailable {
                    NavigationLink {
                        InsightsView(
                            repository: repository,
                            onUnauthorized: appModel.expireSessionCallback()
                        )
                    } label: {
                        Label("Insights", systemImage: "chart.bar.xaxis")
                    }
                    .disabled(appModel.isOffline)
                    .accessibilityHint("Usage, activity and people for the agents and conversations you can see.")
                }

                if appModel.user?.role == RolePermissionRules.adminRole {
                    NavigationLink {
                        RolePermissionsView(
                            repository: repository,
                            onSaved: { await appModel.refreshAuthenticatedServerPolicy() },
                            onUnauthorized: appModel.expireSessionCallback()
                        )
                    } label: {
                        Label("Admin Settings", systemImage: "person.badge.shield.checkmark")
                    }
                    .disabled(appModel.isOffline)
                    .accessibilityHint("Choose what each role may do with prompts, agents, memories, MCP servers, skills, the marketplace and API agents.")
                }
            }

            NavigationLink {
                ServersSettingsPage(appModel: appModel, dismissing: { dismiss() })
            } label: {
                LabeledContent {
                    if let name = appModel.selectedServer?.displayName, !name.isEmpty {
                        Text(name)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    }
                } label: {
                    Label("Server", systemImage: "server.rack")
                }
            }
            .accessibilityIdentifier("settings-server")
            .accessibilityHint(
                "Review saved LibreChat servers, add another one, or switch the active connection."
            )
        }
    }

    private var appLockBinding: Binding<Bool> {
        Binding(
            get: { appModel.isAppLockEnabled },
            set: { newValue in Task { appLockProblem = await appModel.setAppLockEnabled(newValue) } }
        )
    }
}

private struct SettingsPolicyKey: Equatable {
    let account: AccountID?
    let profile: ServerProfileID?
    let role: String?
    let refreshing: Bool

    @MainActor
    init(appModel: AppModel) {
        account = appModel.user?.id
        profile = appModel.selectedServer?.id
        role = appModel.user?.role
        refreshing = appModel.isRefreshingServerPolicy
    }
}

private struct SettingsAccountRow: View {
    let appModel: AppModel
    @Environment(\.fetchServerImage) private var fetchServerImage
    @State private var loadedAvatar: UIImage?

    private var title: String {
        appModel.user?.displayName ?? "Profile and account"
    }

    private var subtitle: String {
        if let email = appModel.user?.email, !email.isEmpty, email != appModel.user?.displayName {
            return email
        }
        return "Profile and account"
    }

    var body: some View {
        HStack(spacing: 12) {
            avatar
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 2)
        .task(id: appModel.user?.avatarURL) {
            await loadAvatar()
        }
    }

    @ViewBuilder
    private var avatar: some View {
        if let loadedAvatar {
            Image(uiImage: loadedAvatar)
                .resizable()
                .scaledToFill()
                .clipShape(Circle())
                .overlay { Circle().stroke(Color.primary.opacity(0.1), lineWidth: 1) }
        } else {
            InitialsAvatar(seed: appModel.user?.displayName ?? "", size: 40)
        }
    }

    private func loadAvatar() async {
        guard let url = appModel.user?.avatarURL else {
            loadedAvatar = nil
            return
        }
        if let cached = ServerEntityImageStore.cachedImage(for: url) {
            loadedAvatar = cached
            return
        }
        loadedAvatar = nil
        let sessionGeneration = ServerEntityImageStore.currentSessionGeneration()
        guard let data = await fetchServerImage(url),
              !Task.isCancelled,
              let decoded = ServerEntityImageStore.downsampledImage(from: data) else { return }
        ServerEntityImageStore.store(decoded, for: url, sessionGeneration: sessionGeneration)
        loadedAvatar = decoded
    }
}

private struct ModelsAndAISettingsPage: View {
    let appModel: AppModel
    let repository: LibreChatRepository
    @State private var codeEnvironmentsAvailable = false
    @State private var loadedPolicyKey: SettingsPolicyKey?

    private var showsPersonalizationSection: Bool {
        appModel.selectedServer?.capabilities?.supportsMemories == true
            || appModel.canUseSkills
            || appModel.selectedServer?.capabilities?.supportsSkills == true
    }

    var body: some View {
        Form {
            if showsPersonalizationSection {
                Section("Memory & skills") {
                    if appModel.selectedServer?.capabilities?.supportsMemories == true {
                        if appModel.canBrowseMemories,
                           let permissions = appModel.memoryPermissions {
                            NavigationLink {
                                MemoriesView(
                                    appModel: appModel,
                                    repository: repository,
                                    permissions: permissions
                                )
                            } label: {
                                Label("Memory", systemImage: "brain.head.profile")
                            }
                            .accessibilityHint("Review and manage facts LibreChat may use in future responses.")
                        } else {
                            Label("Memory is unavailable for this account", systemImage: "brain.head.profile")
                                .foregroundStyle(.secondary)
                        }
                    }

                    if appModel.canUseSkills {
                        NavigationLink {
                            SkillsView(
                                repository: repository,
                                onUnauthorized: appModel.expireSessionCallback()
                            )
                        } label: {
                            Label("Skills", systemImage: "wand.and.stars")
                        }
                        .disabled(appModel.isOffline)
                        .accessibilityHint("Create, edit, and delete skills.")
                    }

                    if appModel.selectedServer?.capabilities?.supportsSkills == true {
                        if appModel.canUseSkills {
                            NavigationLink {
                                SkillsManagementView(appModel: appModel, repository: repository)
                            } label: {
                                Label("Account Skills", systemImage: "wand.and.stars")
                            }
                            .accessibilityHint(
                                "Review live Skills and change which ones are active for this LibreChat account."
                            )
                            .accessibilityIdentifier("settings-skills-management")
                        } else {
                            Label("Skills are unavailable for this account", systemImage: "wand.and.stars")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("Credentials & tools") {
                NavigationLink {
                    UserKeysView(appModel: appModel, repository: repository)
                } label: {
                    Label("Provider credentials", systemImage: "key.horizontal")
                }
                .accessibilityHint(
                    "Manage account-scoped provider credentials requested by this LibreChat server."
                )

                if appModel.canUseAgentAPIKeys {
                    NavigationLink {
                        AgentAPIKeysView(repository: repository)
                    } label: {
                        Label("Agent API keys", systemImage: "key.viewfinder")
                    }
                    .accessibilityHint("Create and revoke personal keys that run your agents through the API.")
                }

                if appModel.selectedServer?.capabilities?.supportsMCP == true {
                    if appModel.canBrowseMCPConnections {
                        NavigationLink {
                            MCPConnectionsView(appModel: appModel, repository: repository)
                        } label: {
                            Label("MCP connections", systemImage: "point.3.connected.trianglepath.dotted")
                        }
                        .accessibilityHint("Shows live connection and authorization status reported by LibreChat.")
                    } else {
                        Label(
                            "MCP connections are unavailable for this account",
                            systemImage: "point.3.connected.trianglepath.dotted"
                        )
                        .foregroundStyle(.secondary)
                    }
                }

                if codeEnvironmentsAvailable {
                    NavigationLink {
                        CodeEnvironmentsView(repository: repository, onUnauthorized: appModel.expireSessionCallback())
                    } label: {
                        Label("Code environments", systemImage: "terminal")
                    }
                    .disabled(appModel.isOffline)
                    .accessibilityHint("Connect, check and revoke the code workers on machines you control.")
                }
            }
        }
        .navigationTitle("Models & AI")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: SettingsPolicyKey(appModel: appModel)) {
            let key = SettingsPolicyKey(appModel: appModel)
            if key.refreshing {
                loadedPolicyKey = nil
                codeEnvironmentsAvailable = false
                return
            }
            if let loadedPolicyKey, loadedPolicyKey != key {
                codeEnvironmentsAvailable = false
            }
            guard loadedPolicyKey != key else { return }
            let available = await repository.codeEnvironmentsAvailable()
            guard !Task.isCancelled else { return }
            codeEnvironmentsAvailable = available
            loadedPolicyKey = key
        }
    }
}

private struct AutomationsSettingsPage: View {
    let appModel: AppModel
    let repository: LibreChatRepository
    let openConversation: ((LibreChatDomain.Conversation) -> Void)?
    let dismissSheet: @MainActor () -> Void

    @State private var setup: EventContext?
    @State private var events: EventContext?
    @State private var schedules: ScheduleContext?
    @State private var loadedPolicyKey: SettingsPolicyKey?

    var body: some View {
        Form {
            Section {
                if let profile = appModel.selectedServer, let account = appModel.user?.id {
                    let owner = ReviewOwner(profile: profile.id, account: account, server: profile.baseURL)
                    NavigationLink {
                        ResponseReviewView(owner: owner, repository: repository,
                                           onUnauthorized: appModel.expireSessionCallback())
                            .id(owner)
                    } label: {
                        Label("Response review", systemImage: "checkmark.bubble")
                    }
                    .disabled(appModel.isOffline)
                }
                if let events, events.account == appModel.user?.id,
                   events.profile == appModel.selectedServer?.id, events.role == appModel.user?.role {
                    NavigationLink {
                        EventActivityView(repository: repository, context: events,
                                          onUnauthorized: appModel.expireSessionCallback(),
                                          openConversation: openConversation.map { open in
                            { conversation in
                                open(conversation)
                                dismissSheet()
                            }
                        })
                    } label: {
                        Label("Agent events", systemImage: "bolt.horizontal.circle")
                    }
                    .disabled(appModel.isOffline)
                }
                if let setup, setup.account == appModel.user?.id, setup.profile == appModel.selectedServer?.id,
                   setup.role == appModel.user?.role {
                    NavigationLink {
                        EventSetupView(repository: repository, context: setup,
                                       onUnauthorized: appModel.expireSessionCallback())
                            .id(setup.account)
                    } label: {
                        Label("Event connections", systemImage: "link.circle")
                    }
                    .disabled(appModel.isOffline)
                }
                if let schedules, schedules.account == appModel.user?.id,
                   schedules.profile == appModel.selectedServer?.id, schedules.role == appModel.user?.role {
                    NavigationLink {
                        SchedulesView(repository: repository, context: schedules, canUseProjects: appModel.canUseProjects,
                                      onUnauthorized: appModel.expireSessionCallback(),
                                      openConversation: openConversation.map { open in
                            { conversation in
                                open(conversation)
                                dismissSheet()
                            }
                        })
                    } label: {
                        Label("Schedules", systemImage: "calendar.badge.clock")
                    }
                    .disabled(appModel.isOffline)
                }
            }
        }
        .navigationTitle("Automations")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: SettingsPolicyKey(appModel: appModel)) {
            let key = SettingsPolicyKey(appModel: appModel)
            if key.refreshing {
                loadedPolicyKey = nil
                setup = nil
                events = nil
                schedules = nil
                return
            }
            if let loadedPolicyKey, loadedPolicyKey != key {
                setup = nil
                events = nil
                schedules = nil
            }
            guard loadedPolicyKey != key else { return }
            let activity = await repository.eventContext
            let access = await repository.scheduleContext
            guard !Task.isCancelled else { return }
            events = activity
            schedules = access
            guard let context = await repository.setupContext else {
                loadedPolicyKey = key
                return
            }
            // Keep the entry reachable for retry if discovery failed transiently.
            let grants = try? await repository.setupRead(EventSetup.access, context)
            guard !Task.isCancelled else { return }
            if grants?.canList != false { setup = context }
            loadedPolicyKey = key
        }
    }
}

private struct IntegrationsSettingsPage: View {
    let appModel: AppModel
    let repository: LibreChatRepository
    @State private var langfuse: LangfuseContext?
    @State private var loadedPolicyKey: SettingsPolicyKey?

    var body: some View {
        Form {
            if let user = appModel.user, let profile = appModel.selectedServer {
                Section {
                    let owner = ReviewOwner(profile: profile.id, account: user.id, server: profile.baseURL)
                    let client = ChannelClient(owner: owner, repository: repository,
                                               accountName: user.email ?? user.name ?? user.id.rawValue,
                                               onUnauthorized: appModel.expireSessionCallback())
                    ForEach(ChatProvider.allCases) { provider in
                        NavigationLink {
                            ChannelSettings(client: client, service: provider).id(owner)
                        } label: {
                            Label(provider.name, systemImage: provider == .discord ? "bubble.left.and.bubble.right" : "number")
                        }
                    }
                    if let langfuse {
                        NavigationLink {
                            LangfuseSettingsView(repository: repository, context: langfuse,
                                                onUnauthorized: appModel.expireSessionCallback())
                        } label: {
                            Label("Langfuse", systemImage: "point.3.connected.trianglepath.dotted")
                        }
                    }
                }
                .disabled(appModel.isOffline)
            }
        }
        .navigationTitle("Integrations")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: SettingsPolicyKey(appModel: appModel)) {
            let key = SettingsPolicyKey(appModel: appModel)
            if key.refreshing {
                loadedPolicyKey = nil
                langfuse = nil
                return
            }
            if let loadedPolicyKey, loadedPolicyKey != key {
                langfuse = nil
            }
            guard loadedPolicyKey != key else { return }
            let current = await repository.langfuseContext()
            guard !Task.isCancelled else { return }
            langfuse = current
            loadedPolicyKey = key
        }
    }
}

/// Two-factor authentication controls, moved behind the settings hub.
private struct SecuritySettingsPage: View {
    let appModel: AppModel
    @State private var twoFactorSetup: TwoFactorSetup?
    @State private var verificationCode = ""
    @State private var accountProof = ""
    @State private var usesBackupCode = false
    @State private var backupCodes: [String] = []
    @State private var isSettingUpAuthenticator = false
    @State private var isRegeneratingBackupCodes = false
    @State private var isPerforming = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            if appModel.selectedServer?.capabilities?.supportsTwoFactorAuth != false {
                twoFactorSection
            }
            if appModel.canManagePasskeys, let repository = appModel.repository {
                Section {
                    NavigationLink {
                        PasskeysView(repository: repository, serverURL: appModel.selectedServer?.baseURL)
                    } label: {
                        Label("Passkeys", systemImage: "person.badge.key")
                    }
                }
            }
            if let repository = appModel.repository {
                PullRequestAccountSection(
                    repository: repository,
                    serverURL: appModel.selectedServer?.baseURL,
                    onUnauthorized: appModel.expireSessionCallback()
                )
            }
            if let errorMessage {
                Section { ProblemLabel(errorMessage) }
            }
        }
        .navigationTitle("Sign-in and security")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            // Backup codes are deliberately scoped to this presentation only.
            // They outlast a visit to the authenticator app, but hidden.
            backupCodes.removeAll(keepingCapacity: false)
            twoFactorSetup = nil
            accountProof = ""
            verificationCode = ""
        }
    }

    private var twoFactorSection: some View {
        Section("Two-factor authentication") {
            if let setup = twoFactorSetup {
                if let secret = setup.secret {
                    LabeledContent("Setup key") { SetupKeyText(secret: secret) }.hiddenWhileAway()
                }
                TextField("Authenticator code", text: $verificationCode)
                    .textContentType(.oneTimeCode)
                    .keyboardType(.numberPad)
                    .hiddenWhileAway()
                Button("Verify and enable") {
                    perform {
                        try await appModel.confirmTwoFactorSetup(code: verificationCode)
                        twoFactorSetup = nil
                        verificationCode = ""
                    }
                }
                .disabled(verificationCode.count < 6 || isPerforming)
            } else if appModel.user?.twoFactorEnabled != true {
                // Setup is offered only while the server has NOT explicitly
                // confirmed 2FA: an already-enabled account must never see it
                // alongside the regenerate/disable controls below.
                Button("Set up authenticator") {
                    guard !isSettingUpAuthenticator else { return }
                    isSettingUpAuthenticator = true
                    Task {
                        defer { isSettingUpAuthenticator = false }
                        perform {
                            let setup = try await appModel.beginTwoFactorSetup()
                            twoFactorSetup = setup
                            backupCodes = setup.backupCodes
                        }
                    }
                }
                .disabled(isSettingUpAuthenticator)
            }

            // Regeneration and disabling are only meaningful when the server
            // has explicitly confirmed 2FA is enabled.
            if appModel.user?.twoFactorEnabled == true {
                Picker("Verification method", selection: $usesBackupCode) {
                    Text("Authenticator").tag(false)
                    Text("Backup code").tag(true)
                }
                .pickerStyle(.segmented)

                SecureField(usesBackupCode ? "Backup code" : "Authenticator code", text: $accountProof)
                    .textContentType(.oneTimeCode)
                    .keyboardType(usesBackupCode ? .asciiCapable : .numberPad)

                Button("Regenerate backup codes") {
                    guard !isRegeneratingBackupCodes else { return }
                    isRegeneratingBackupCodes = true
                    Task {
                        // The flag must span the actual network request, not
                        // just the scheduling of it.
                        defer { isRegeneratingBackupCodes = false }
                        errorMessage = nil
                        do {
                            backupCodes = try await appModel.regenerateBackupCodes(proof: selectedProof)
                        } catch {
                            errorMessage = error.userFacingMessage
                        }
                    }
                }
                .disabled(accountProof.isEmpty || isRegeneratingBackupCodes)
                Button("Disable two-factor authentication", role: .destructive) {
                    perform {
                        try await appModel.disableTwoFactor(proof: selectedProof)
                        accountProof = ""
                    }
                }
                .disabled(accountProof.isEmpty || isPerforming)
            }

            if !backupCodes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Save these codes now. They will disappear when you leave this page.").font(.caption)
                    BackupCodeList(codes: backupCodes)
                }
            }
        }
    }

    private var selectedProof: TwoFactorProof {
        usesBackupCode ? .backupCode(accountProof) : .authenticatorCode(accountProof)
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !isPerforming else { return }
        isPerforming = true
        errorMessage = nil
        Task {
            defer { isPerforming = false }
            do { try await operation() }
            catch { errorMessage = error.userFacingMessage }
        }
    }
}

/// Saved-server management behind the settings hub: switch, add, remove.
private struct ServersSettingsPage: View {
    let appModel: AppModel
    let dismissing: @MainActor () -> Void

    var body: some View {
        Form {
            if let profile = appModel.selectedServer {
                Section("Active server") {
                    LabeledContent("Server", value: profile.displayName)
                    LabeledContent("Address", value: profile.baseURL.absoluteString)
                    if let user = appModel.user { LabeledContent("Account", value: user.displayName) }
                }
            }

            Section("Saved servers") {
                ForEach(appModel.profiles) { profile in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(profile.displayName)
                            Text(profile.baseURL.absoluteString).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if profile.id == appModel.selectedServer?.id { Image(systemName: "checkmark") }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard profile.id != appModel.selectedServer?.id else { return }
                        Task { await appModel.select(profile: profile); dismissing() }
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) { Task { await appModel.removeProfile(profile) } }
                    }
                }
                Button("Add server", systemImage: "plus") {
                    Task { await appModel.chooseAnotherServer(); dismissing() }
                }
            }
        }
        .navigationTitle("Servers")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Chat archive, import, bulk actions, and local device cache controls.
private struct DataControlsSettingsPage: View {
    let appModel: AppModel
    let conversationListModel: ConversationListModel?
    let openConversation: ((LibreChatDomain.Conversation) -> Void)?
    let includeConversation: ((LibreChatDomain.Conversation) -> Void)?
    let dismissSheet: @MainActor () -> Void

    var body: some View {
        Form {
            if let repository = appModel.repository {
                Section("Chats") {
                    NavigationLink {
                        ArchivedConversationsView(
                            repository: repository,
                            onUnauthorized: appModel.expireSessionCallback(),
                            onUnarchived: { conversation in
                                includeConversation?(conversation)
                            },
                            onOpen: { conversation in
                                openConversation?(conversation)
                                dismissSheet()
                            }
                        )
                    } label: {
                        Label("Archived chats", systemImage: "archivebox")
                    }
                    .disabled(appModel.isOffline)

                    ConversationImportRow(appModel: appModel) {
                        await conversationListModel?.reload()
                    }

                    ChatBulkActionRows(appModel: appModel) {
                        await conversationListModel?.reload()
                    }
                }
            }

            Section {
                Button("Delete saved data", role: .destructive) {
                    Task { await appModel.clearCache() }
                }
                .disabled(!appModel.cacheHealth.allowsUserInitiatedClear)
                .accessibilityHint(
                    appModel.cacheHealth.allowsUserInitiatedClear
                        ? "Deletes saved data for the active server account."
                        : "Not possible because the saved data could not be opened."
                )
                .accessibilityIdentifier("settings-clear-cache")
            } header: {
                Text("On this device")
            } footer: {
                Text("Removes saved conversations, messages, and drafts for the active account from this device. Server data is untouched.")
            }

            if let repairNotice = appModel.cacheRepairNotice {
                Section("Storage health") {
                    Label(repairNotice, systemImage: "externaldrive.badge.exclamationmark")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings-cache-repair-notice")
                }
            }
        }
        .navigationTitle("Data controls")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AccountProfileView: View {
    let appModel: AppModel

    @Environment(\.fetchServerImage) private var fetchServerImage
    @Environment(\.sceneActivity) private var sceneActivity
    @State private var loadedAvatar: UIImage?
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var isRefreshing = false
    @State private var isUploadingAvatar = false
    @State private var isShowingDeletion = false
    @State private var isChangingEmail = false
    @State private var errorMessage: String?
    @State private var announcementState = AccessibilityAnnouncementState()

    var body: some View {
        Form {
            profileHeader

            if let user = appModel.user {
                Section("Account details") {
                    if appModel.canChangeDisplayName {
                        NavigationLink {
                            DisplayNameEditor(appModel: appModel, currentName: user.name ?? "")
                        } label: {
                            LabeledContent("Name", value: user.name ?? "Not set")
                        }
                    } else {
                        profileValue("Name", user.name)
                    }
                    profileValue("Username", user.username)
                    profileValue("Email", user.email)
                    if appModel.canChangeEmail {
                        Button("Change email address") { isChangingEmail = true }
                    }
                    profileValue("Role", user.role)
                }

                Section("Security") {
                    LabeledContent(
                        "Two-factor authentication",
                        value: user.twoFactorEnabled == true ? "Enabled" : "Not enabled"
                    )
                }
            }

            Section("Delete account") {
                if appModel.canDeleteAccount {
                    Button("Delete LibreChat account", role: .destructive) {
                        isShowingDeletion = true
                    }
                    .accessibilityHint(
                        "Opens a final confirmation. This permanently deletes server data and cannot be undone."
                    )
                } else if appModel.authenticatedServerPolicyUnavailable {
                    Label(
                        "Your account cannot be deleted right now because the server’s rules could not be loaded. Try again later.",
                        systemImage: "exclamationmark.shield"
                    )
                    .foregroundStyle(.secondary)
                } else {
                    Label(
                        "This server does not allow account deletion here.",
                        systemImage: "hand.raised"
                    )
                    .foregroundStyle(.secondary)
                }
            }

            if let errorMessage {
                Section {
                    ProblemLabel(errorMessage)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("account-profile-error")
                }
            }
        }
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await refreshProfile() }
        .task {
            await refreshProfile()
            await loadAvatar()
        }
        .onChange(of: selectedPhoto) { _, item in
            guard let item else { return }
            Task { await uploadAvatar(item) }
        }
        .onChange(of: appModel.user?.avatarURL) { _, _ in
            Task { await loadAvatar() }
        }
        .onChange(of: errorMessage) { _, value in
            if let announcement = announcementState.announcement(for: value) {
                UIAccessibility.post(notification: .announcement, argument: announcement)
            }
        }
        .sheet(isPresented: $isChangingEmail) {
            EmailChangeSheet(appModel: appModel, currentEmail: appModel.user?.email ?? "")
        }
        .sheet(isPresented: $isShowingDeletion) {
            AccountDeletionView(appModel: appModel)
        }
    }

    private var profileHeader: some View {
        Section {
            VStack(spacing: 14) {
                accountAvatar
                    .frame(width: 92, height: 92)

                VStack(spacing: 3) {
                    Text(appModel.user?.displayName ?? "LibreChat account")
                        .font(.title3.weight(.semibold))
                    if let email = appModel.user?.email, !email.isEmpty {
                        Text(email)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                if isUploadingAvatar {
                    ProgressView("Uploading profile image…")
                } else {
                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label("Change profile image", systemImage: "photo")
                    }
                    .disabled(appModel.isOffline)
                    .accessibilityHint(
                        appModel.isOffline
                            ? "Reconnect to LibreChat before changing the profile image."
                            : "Choose a PNG or JPEG image. The server's profile-image size limit applies."
                    )
                    .accessibilityIdentifier("account-avatar-picker")
                }

                if isRefreshing { ProgressView("Refreshing account…") }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private var accountAvatar: some View {
        if let loadedAvatar {
            Image(uiImage: loadedAvatar)
                .resizable()
                .scaledToFill()
                .clipShape(Circle())
                .overlay { Circle().stroke(Color.primary.opacity(0.1), lineWidth: 1) }
                .accessibilityLabel("Profile image")
        } else if appModel.user?.avatarURL != nil {
            // Avatar URL exists but the bytes are still in flight.
            ProgressView()
                .accessibilityLabel("Loading profile image")
        } else {
            avatarPlaceholder
        }
    }

    /// LibreChat-web's default avatar: dicebear initials on its fixed
    /// 14-color palette, seeded by the account name.
    private var avatarPlaceholder: some View {
        InitialsAvatar(seed: appModel.user?.displayName ?? "", size: 92)
            .accessibilityLabel("Default profile image")
    }

    /// Server avatars sit behind secure image links: they load through the
    /// profile's authenticated transport, never a bare AsyncImage.
    private func loadAvatar() async {
        guard let url = appModel.user?.avatarURL else {
            loadedAvatar = nil
            return
        }
        if let cached = ServerEntityImageStore.cachedImage(for: url) {
            loadedAvatar = cached
            return
        }
        loadedAvatar = nil
        let sessionGeneration = ServerEntityImageStore.currentSessionGeneration()
        guard let data = await fetchServerImage(url),
              !Task.isCancelled,
              let decoded = ServerEntityImageStore.downsampledImage(from: data) else { return }
        ServerEntityImageStore.store(decoded, for: url, sessionGeneration: sessionGeneration)
        loadedAvatar = decoded
    }

    @ViewBuilder
    private func profileValue(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            LabeledContent(label, value: value)
        }
    }

    private func refreshProfile() async {
        guard !isRefreshing, !appModel.isOffline else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            _ = try await appModel.refreshAccountProfile()
            errorMessage = nil
        } catch LibreChatProtocolError.unauthorized {
            await appModel.expireSession()
        } catch {
            errorMessage = error.userFacingMessage
        }
    }

    private func uploadAvatar(_ item: PhotosPickerItem) async {
        guard !isUploadingAvatar else { return }
        isUploadingAvatar = true
        defer {
            isUploadingAvatar = false
            selectedPhoto = nil
        }
        do {
            var data = try await item.loadTransferable(type: Data.self)
            // Library photos commonly arrive as HEIC/HEIF; the upload
            // contract accepts PNG and JPEG, so transcode those sources to
            // JPEG (pixel-limited) before the format validation.
            if data != nil, Self.avatarMIMEType(data!) == nil {
                data = try Self.jpegTranscoded(data!)
            }
            guard var data else { throw AccountProfileError.unsupportedAvatarFormat }
            // A valid image can still exceed the server's byte limit
            // (full-resolution library photos routinely do): downscale and
            // re-encode until it fits instead of failing the upload.
            if data.count > LibreChatAccountProfileAPI.maximumAvatarBytes {
                data = try Self.avatarFittedToByteLimit(data)
            }
            guard let mimeType = Self.avatarMIMEType(data) else {
                throw AccountProfileError.unsupportedAvatarFormat
            }
            _ = try await appModel.uploadAccountAvatar(
                AccountAvatarUpload(data: data, mimeType: mimeType)
            )
            errorMessage = nil
            AccessibilityAnnouncement.post(
                "Profile image updated",
                isActive: sceneActivity.isActive
            )
        } catch LibreChatProtocolError.unauthorized {
            await appModel.expireSession()
        } catch {
            errorMessage = error.userFacingMessage
        }
    }

    /// Re-encodes unsupported source formats (HEIC/HEIF) as JPEG through a
    /// pixel-limited ImageIO decode.
    private static func jpegTranscoded(
        _ data: Data,
        maxPixel: Int = 4_096,
        quality: CGFloat = 0.9
    ) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(
                  source,
                  0,
                  [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                  ] as CFDictionary
              ) else {
            throw AccountProfileError.unsupportedAvatarFormat
        }
        let jpeg = UIImage(cgImage: cgImage).jpegData(compressionQuality: quality)
        guard let jpeg, !jpeg.isEmpty else {
            throw AccountProfileError.unsupportedAvatarFormat
        }
        return jpeg
    }

    /// Progressively smaller re-encodes for valid-but-oversized avatars; the
    /// final rung (512px) sits far below the byte limit for any photographic
    /// content, so exhaustion means the source is unusable.
    private static func avatarFittedToByteLimit(_ data: Data) throws -> Data {
        let limit = LibreChatAccountProfileAPI.maximumAvatarBytes
        let ladder: [(pixel: Int, quality: CGFloat)] = [
            (2_048, 0.85), (1_536, 0.8), (1_024, 0.75), (768, 0.65), (512, 0.55)
        ]
        for step in ladder {
            if let fitted = try? Self.jpegTranscoded(data, maxPixel: step.pixel, quality: step.quality),
               fitted.count <= limit {
                return fitted
            }
        }
        throw AccountProfileError.avatarTooLarge(maximumBytes: limit)
    }

    private static func avatarMIMEType(_ data: Data) -> String? {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            return "image/png"
        }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        return nil
    }
}

private struct AccountDeletionView: View {
    let appModel: AppModel

    @Environment(\.dismiss) private var dismiss
    @State private var confirmation = ""
    @State private var verification = ""
    @State private var usesBackupCode = false
    @State private var isDeleting = false
    @State private var isOutcomeUnknown = false
    @State private var errorMessage: String?
    @State private var announcementState = AccessibilityAnnouncementState()

    private var requiresTwoFactor: Bool { appModel.user?.twoFactorEnabled == true }
    private var canSubmit: Bool {
        confirmation == "DELETE"
            && (!requiresTwoFactor || !verification.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            && !isDeleting
            && !isOutcomeUnknown
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("This permanently deletes the account from this LibreChat server.", systemImage: "trash.slash")
                        .font(.headline)
                    Text("Your chats, messages, files, agents, prompts, memories, connections and all other data of this account are deleted. This cannot be undone.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section("Confirm") {
                    TextField("Type DELETE", text: $confirmation)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("delete-account-confirmation")

                    if requiresTwoFactor {
                        Picker("Verification method", selection: $usesBackupCode) {
                            Text("Authenticator").tag(false)
                            Text("Backup code").tag(true)
                        }
                        .pickerStyle(.segmented)

                        SecureField(
                            usesBackupCode ? "Backup code" : "Authenticator code",
                            text: $verification
                        )
                        .textContentType(.oneTimeCode)
                        .keyboardType(usesBackupCode ? .asciiCapable : .numberPad)
                        .accessibilityIdentifier("delete-account-proof")
                    }
                }

                if isOutcomeUnknown {
                    Section {
                        Label(
                            "The server may have completed deletion. This screen will not send the request again. Close Settings and sign in to check the account state.",
                            systemImage: "exclamationmark.arrow.triangle.2.circlepath"
                        )
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("delete-account-uncertain")
                    }
                } else if let errorMessage {
                    Section {
                        ProblemLabel(errorMessage)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Section {
                    Button(role: .destructive) {
                        deleteAccount()
                    } label: {
                        if isDeleting {
                            ProgressView().frame(maxWidth: .infinity)
                        } else {
                            Text("Delete account").frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(!canSubmit)
                    .accessibilityHint(
                        isOutcomeUnknown
                            ? "Disabled because the previous request may already have deleted the account."
                            : "Permanently deletes the current server account."
                    )
                    .accessibilityIdentifier("delete-account-submit")
                }
            }
            .navigationTitle("Delete account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isDeleting)
                }
            }
        }
        .interactiveDismissDisabled(isDeleting)
        .onChange(of: errorMessage) { _, value in
            if let announcement = announcementState.announcement(for: value) {
                UIAccessibility.post(notification: .announcement, argument: announcement)
            }
        }
        .onDisappear {
            verification = ""
            confirmation = ""
        }
    }

    private func deleteAccount() {
        guard canSubmit else { return }
        isDeleting = true
        errorMessage = nil
        let normalized = verification.trimmingCharacters(in: .whitespacesAndNewlines)
        let proof: TwoFactorProof? = requiresTwoFactor
            ? (usesBackupCode ? .backupCode(normalized) : .authenticatorCode(normalized))
            : nil
        Task {
            do {
                try await appModel.deleteCurrentAccount(proof: proof)
                verification = ""
                confirmation = ""
                isDeleting = false
                dismiss()
            } catch AccountDeletionError.outcomeUnknown {
                verification = ""
                isDeleting = false
                isOutcomeUnknown = true
                errorMessage = AccountDeletionError.outcomeUnknown.errorDescription
            } catch LibreChatProtocolError.unauthorized {
                verification = ""
                isDeleting = false
                await appModel.expireSession()
                dismiss()
            } catch {
                verification = ""
                isDeleting = false
                errorMessage = error.userFacingMessage
            }
        }
    }
}

struct AppLockView: View {
    let appModel: AppModel

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.shield.fill").font(.system(size: 52)).foregroundStyle(.tint)
            Text("LibreChat is locked").font(.title.bold()).multilineTextAlignment(.center)
            if let problem = appModel.unlockProblem {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button {
                Task { await appModel.unlockApp() }
            } label: {
                Text("Unlock").frame(maxWidth: .infinity)
            }
            .buttonStyle(.main)
            .controlSize(.large)
        }
        .frame(maxWidth: 320)
        .padding(32)
        .adaptiveSurface(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .padding()
    }
}
