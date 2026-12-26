import Foundation
import LibreChatDomain
import LibreChatProtocol

extension AppModel {
    var user: UserAccount? { authenticationState.user }
    var cacheHealth: CacheHealth { dependencies.cacheHealth }
    var cacheRepairNotice: String? { cacheHealth.repairNotice }
    var repository: LibreChatRepository? { activeRuntime?.repository }
    var pendingTwoFactorToken: String? {
        if case let .awaitingTwoFactor(challenge) = authenticationState, challenge.purpose == .verification {
            return challenge.temporaryToken
        }
        return nil
    }
    var pendingTwoFactorEnrollment: TwoFactorChallenge? {
        if case let .awaitingTwoFactor(challenge) = authenticationState, challenge.purpose == .enrollment {
            return challenge
        }
        return nil
    }
    var isOffline: Bool { authenticationState.isReadOnly }
    /// The balance settings when the server keeps balances; post-login only.
    var balanceConfiguration: BalanceConfiguration? {
        guard let configuration = compatibility?.capabilities.balance ?? selectedServer?.capabilities?.balance,
              configuration.enabled else { return nil }
        return configuration
    }
    var canGenerate: Bool {
        guard !isOffline else { return false }
        return compatibility?.capabilities.generation.canGenerate
            ?? selectedServer?.capabilities?.generation.canGenerate
            ?? true
    }
    var canUseVoiceDictation: Bool {
        guard !isOffline else { return false }
        return compatibility?.capabilities.speechCapabilities?.supportsSpeechToText
            ?? selectedServer?.capabilities?.speechCapabilities?.supportsSpeechToText
            ?? false
    }
    var canUseReadAloud: Bool {
        guard !isOffline else { return false }
        return compatibility?.capabilities.speechCapabilities?.supportsTextToSpeech
            ?? selectedServer?.capabilities?.speechCapabilities?.supportsTextToSpeech
            ?? false
    }
    var compatibilityWarning: String? {
        compatibility?.warnings.first?.message
            ?? selectedServer?.capabilities.flatMap { capabilities in
                if case .unsupported = capabilities.generation {
                    return "You can read your chats here, but this server is too old for sending from the app. Ask its owner to update LibreChat."
                }
                return nil
            }
    }
    var browserAuthenticationMethods: [AuthenticationMethod] {
        let methods = compatibility?.capabilities.authenticationMethods
            ?? selectedServer?.capabilities?.authenticationMethods
            ?? []
        return methods.filter { $0 != .email && $0 != .ldap }.sorted { $0.rawValue < $1.rawValue }
    }
    var supportsBrowserAuthentication: Bool {
        compatibility?.capabilities.supportsMobileAuthentication
            ?? selectedServer?.capabilities?.supportsMobileAuthentication
            ?? false
    }
    var canUseEmailLogin: Bool {
        if let preLogin = compatibility?.capabilities.preLogin
            ?? selectedServer?.capabilities?.preLogin {
            return preLogin.emailLoginEnabled
        }
        let methods = compatibility?.capabilities.authenticationMethods
            ?? selectedServer?.capabilities?.authenticationMethods
        return methods?.contains(.email) ?? true
    }
    var canRequestPasswordReset: Bool {
        guard let preLogin = compatibility?.capabilities.preLogin
            ?? selectedServer?.capabilities?.preLogin else { return false }
        return preLogin.emailLoginEnabled && preLogin.passwordResetEnabled
    }
    var canResendEmailVerification: Bool {
        guard let preLogin = compatibility?.capabilities.preLogin
            ?? selectedServer?.capabilities?.preLogin else { return false }
        return preLogin.emailLoginEnabled && preLogin.emailDeliveryEnabled
    }
    var canRegisterAccount: Bool {
        guard let preLogin = compatibility?.capabilities.preLogin
            ?? selectedServer?.capabilities?.preLogin else { return false }
        return preLogin.emailLoginEnabled
            && preLogin.registrationEnabled
            && !preLogin.requiresWebChallenge
    }
    var registrationRequiresBrowserChallenge: Bool {
        guard let preLogin = compatibility?.capabilities.preLogin
            ?? selectedServer?.capabilities?.preLogin else { return false }
        return preLogin.registrationEnabled && preLogin.requiresWebChallenge
    }
    var registrationMinimumPasswordLength: Int {
        compatibility?.capabilities.preLogin?.minimumPasswordLength
            ?? selectedServer?.capabilities?.preLogin?.minimumPasswordLength
            ?? 8
    }
    var registrationUsesEmailDelivery: Bool {
        compatibility?.capabilities.preLogin?.emailDeliveryEnabled
            ?? selectedServer?.capabilities?.preLogin?.emailDeliveryEnabled
            ?? false
    }
    var publicLegalConfiguration: PublicLegalConfiguration? {
        compatibility?.capabilities.publicLegal
            ?? selectedServer?.capabilities?.publicLegal
    }
    var canShareConversations: Bool {
        guard !isOffline else { return false }
        return compatibility?.capabilities.supportsSharedLinks
            ?? selectedServer?.capabilities?.supportsSharedLinks
            ?? false
    }
    var canSnapshotFilesInSharedLinks: Bool {
        compatibility?.capabilities.supportsSharedLinkFileSnapshots
            ?? selectedServer?.capabilities?.supportsSharedLinkFileSnapshots
            ?? false
    }
    var canUseBookmarks: Bool {
        guard !isOffline else { return false }
        if let discovered = compatibility?.capabilities.supportsBookmarks {
            return discovered
        }
        return selectedServer?.capabilities?.supportsBookmarks == true
    }
    var canDeleteAccount: Bool {
        guard phase == .signedIn, !isOffline else { return false }
        let capabilities = compatibility?.capabilities ?? selectedServer?.capabilities
        return capabilities?.authenticatedPolicyVerified == true
            && capabilities?.supportsAccountDeletion == true
    }
    /// The administrator made every chat temporary, so archived chats are
    /// deleted instead of listed under Archived chats.
    var forcesTemporaryRetention: Bool {
        (compatibility?.capabilities ?? selectedServer?.capabilities)?
            .temporaryChatPolicy?.forcesTemporaryRetention == true
    }

    /// Playground mode: inserting user or assistant turns into a chat's history.
    var canUsePlayground: Bool {
        guard phase == .signedIn, !isOffline else { return false }
        return (compatibility?.capabilities ?? selectedServer?.capabilities)?.supportsPlayground == true
    }

    /// Manual context compaction, and whether it can join a running response.
    var compactionSupport: (idle: Bool, queued: Bool) {
        guard phase == .signedIn, !isOffline else { return (false, false) }
        let capabilities = compatibility?.capabilities ?? selectedServer?.capabilities
        return (capabilities?.supportsCompaction == true, capabilities?.supportsQueuedCompaction == true)
    }

    /// MCP Apps render only when the deployment turned them on.
    var mcpAppsPolicy: MCPAppsPolicy? {
        guard phase == .signedIn, !isOffline,
              let policy = (compatibility?.capabilities ?? selectedServer?.capabilities)?.mcpApps,
              policy.enabled else { return nil }
        return policy
    }

    var temporaryChatPolicy: TemporaryChatPolicy? {
        guard !isOffline else { return nil }
        let capabilities = compatibility?.capabilities ?? selectedServer?.capabilities
        guard capabilities?.authenticatedPolicyVerified == true,
              capabilities?.temporaryChatPolicy?.isAvailable == true else { return nil }
        return capabilities?.temporaryChatPolicy
    }
    var memoryPermissions: MemoryPermissions? {
        compatibility?.capabilities.memoryPermissions
            ?? selectedServer?.capabilities?.memoryPermissions
    }
    var promptPermissions: PromptPermissions? {
        compatibility?.capabilities.promptPermissions
            ?? selectedServer?.capabilities?.promptPermissions
    }
    var agentPermissions: AgentPermissions? {
        compatibility?.capabilities.agentPermissions
            ?? selectedServer?.capabilities?.agentPermissions
    }
    var mcpPermissions: MCPPermissions? {
        compatibility?.capabilities.mcpPermissions
            ?? selectedServer?.capabilities?.mcpPermissions
    }
    var skillPermissions: SkillPermissions? {
        compatibility?.capabilities.skillPermissions
            ?? selectedServer?.capabilities?.skillPermissions
    }
    var canUseSkills: Bool {
        let capabilities = compatibility?.capabilities ?? selectedServer?.capabilities
        return !isOffline
            && capabilities?.authenticatedPolicyVerified == true
            && capabilities?.supportsSkills == true
            && capabilities?.skillPermissions?.use == true
    }
    var canUsePrompts: Bool {
        !isOffline && promptPermissions?.use == true
    }
    /// Both the deployment and the current role must allow project requests.
    var canUseProjects: Bool {
        let capabilities = compatibility?.capabilities ?? selectedServer?.capabilities
        return !isOffline
            && capabilities?.authenticatedPolicyVerified == true
            && capabilities?.supportsProjects == true
            && capabilities?.projectPermissions?.use == true
    }
    /// The web shows personal API keys only to roles with REMOTE_AGENTS.USE.
    var canUseAgentAPIKeys: Bool {
        let capabilities = compatibility?.capabilities ?? selectedServer?.capabilities
        return !isOffline
            && capabilities?.authenticatedPolicyVerified == true
            && capabilities?.canUseAgentAPIKeys == true
    }
    var canCreateProjects: Bool {
        let capabilities = compatibility?.capabilities ?? selectedServer?.capabilities
        return canUseProjects && capabilities?.projectPermissions?.create == true
    }
    var canUsePresets: Bool {
        let capabilities = compatibility?.capabilities ?? selectedServer?.capabilities
        return !isOffline
            && capabilities?.authenticatedPolicyVerified == true
            && capabilities?.supportsPresets == true
    }
    var canBrowseAgents: Bool {
        let capabilities = compatibility?.capabilities ?? selectedServer?.capabilities
        return !isOffline
            && capabilities?.authenticatedPolicyVerified == true
            && capabilities?.supportsAgents == true
            && capabilities?.agentPermissions?.use == true
    }
    var canCreateAgents: Bool {
        let capabilities = compatibility?.capabilities ?? selectedServer?.capabilities
        return !isOffline
            && capabilities?.authenticatedPolicyVerified == true
            && capabilities?.supportsAgents == true
            && capabilities?.agentPermissions?.canManageMetadata == true
    }
    var canBrowseMemories: Bool {
        let capabilities = compatibility?.capabilities ?? selectedServer?.capabilities
        return capabilities?.supportsMemories == true
            && capabilities?.memoryPermissions?.canRead == true
    }
    var canBrowseMCPConnections: Bool {
        let capabilities = compatibility?.capabilities ?? selectedServer?.capabilities
        return !isOffline
            && capabilities?.supportsMCP == true
            && capabilities?.mcpPermissions?.use == true
    }
    var authenticatedServerPolicyUnavailable: Bool {
        guard phase == .signedIn else { return false }
        let capabilities = compatibility?.capabilities ?? selectedServer?.capabilities
        return capabilities?.authenticatedPolicyVerified == false
    }
    var isAppLockEnabled: Bool { appLock.isEnabled }
}
