import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func discoverCapabilities(authenticated: Bool = false) async throws -> CompatibilityResult {
        // A refresh revokes the old projection even if the config read fails.
        // Another discovery or account activation invalidates this generation.
        let discovery = UUID()
        scheduleDiscovery = discovery
        scheduleContext = nil
        setupContext = nil
        eventContext = nil
        var events: EventContext?
        var schedules: ScheduleContext?
        let request = APIRequest<StartupConfigDTO>(
            path: "api/config",
            authorization: authenticated ? .bearer : .none,
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
        let mobileRequest = APIRequest<MobileAuthenticationConfigDTO>(
            path: "api/auth/mobile/config",
            authorization: .none,
            retryPolicy: .idempotent(maximumAttempts: 1)
        )
        let endpointsRequest = APIRequest<JSONValue>(
            path: "api/endpoints",
            authorization: .bearer,
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
        // None of these needs another one's answer, and opening the app waits
        // for all of them, so they travel together.
        let client = runtime.restClient
        let roleName = authenticated ? activeUserRole.flatMap { $0.isEmpty ? nil : $0 } : nil
        async let configResponse = client.send(request)
        async let mobileResponse = client.send(mobileRequest)
        async let endpointsResponse: JSONValue? = try await (authenticated ? client.send(endpointsRequest) : nil)
        async let roleResponse = Self.role(named: roleName, from: client)
        async let speechResponse: SpeechCapabilities? = try await (
            authenticated ? client.send(LibreChatSpeechAPI.configuration()).domainModel() : nil
        )
        let config = try await configResponse
        if discovery == scheduleDiscovery { startupConfiguration = config }
        var result = CapabilityDetector().detect(
            startup: config,
            authenticated: authenticated
        )
        do {
            let mobile = try await mobileResponse
            if mobile.protocolVersion == 1 {
                result.capabilities.supportsMobileAuthentication = true
            }
        } catch {
            // The mobile authorization-code extension is explicitly optional.
        }
        if authenticated {
            do {
                let endpointConfiguration = try await endpointsResponse
                // `/api/config` deliberately does not expose endpoint
                // configuration. Agent availability must be derived from the
                // authenticated endpoint catalog rather than a startup-config
                // heuristic or build version.
                result.capabilities.supportsAgents = endpointConfiguration?
                    .objectValue?["agents"]?.objectValue != nil
                result.capabilities.supportsSkills = endpointConfiguration?
                    .objectValue?["agents"]?.objectValue?["capabilities"]?.arrayValue?
                    .contains(where: { $0.stringValue == "skills" }) == true
            } catch LibreChatProtocolError.unauthorized {
                throw LibreChatProtocolError.unauthorized
            } catch {
                result.capabilities.supportsAgents = false
                result.warnings.append(.featureUnavailable("Agent discovery"))
            }
        }
        if let roleName {
            do {
                guard let role = try await roleResponse else { throw LibreChatProtocolError.invalidResponse }
                if discovery == scheduleDiscovery, let accountID, roleName == activeUserRole,
                   AgentEventsAPI.available(config: config, role: role) {
                    events = EventContext(profile: profile.id, account: accountID, role: roleName,
                                          create: role.permissions?.agentEvents?.create == true)
                }
                if discovery == scheduleDiscovery, let accountID, roleName == activeUserRole,
                   LibreChatSchedulesAPI.available(config: config),
                   role.permissions?.schedules?.use == true {
                    schedules = ScheduleContext(
                        profile: profile.id, account: accountID, role: roleName,
                        canManage: role.permissions?.schedules?.create == true
                    )
                }
                result.capabilities = LibreChatRoleCapabilityMapper.applying(
                    role,
                    to: result.capabilities
                )
                // The current-role response is stronger evidence than loose
                // interface-key matching. The feature entry points still let
                // their own routes return authoritative 403/404 results.
                result.capabilities.supportsMCP = role.mcpPermissions.use
                result.capabilities.supportsMemories = role.memoryPermissions.canRead
                result.capabilities.supportsAgents = result.capabilities.supportsAgents
                    && role.agentPermissions.use
                result.capabilities.supportsSkills = result.capabilities.supportsSkills == true
                    && role.skillPermissions.use
            } catch let error as LibreChatProtocolError {
                if case .unauthorized = error { throw error }
                // Permission discovery is additive. If the current server
                // cannot expose its role contract, keep the capability
                // unknown and fail closed in presentation.
            }
        }
        if authenticated {
            do {
                guard let speech = try await speechResponse else { throw LibreChatProtocolError.invalidResponse }
                result.capabilities.speechCapabilities = speech
                result.capabilities.supportsSpeech = result.capabilities.supportsSpeech
                    || speech.supportsSpeechToText
                    || speech.supportsTextToSpeech
            } catch LibreChatProtocolError.unauthorized {
                throw LibreChatProtocolError.unauthorized
            } catch let LibreChatProtocolError.httpStatus(status, _, _)
                where status == 404 || status == 405 {
                result.capabilities.speechCapabilities = SpeechCapabilities(
                    supportsSpeechToText: false,
                    supportsTextToSpeech: false
                )
            } catch {
                // Keep this feature unknown after transient discovery failure.
                // A later authenticated capability refresh may prove it.
                result.capabilities.speechCapabilities = nil
            }
        }
        if discovery == scheduleDiscovery {
            scheduleContext = schedules
            eventContext = events
            if authenticated, config.agentEventsEnabled == true, config.automationsUnavailable != "clustered",
               let accountID, let role = activeUserRole, !role.isEmpty {
                setupContext = EventContext(profile: profile.id, account: accountID, role: role)
            }
        }
        // An answer for the account before this one must not decide its rights.
        if discovery == scheduleDiscovery {
            profile.capabilities = result.capabilities
            try? await cache.save(profile: profile)
        }
        return result
    }

    private static func role(named name: String?, from client: RESTClient) async throws -> LibreChatRoleDTO? {
        guard let name else { return nil }
        return try await client.send(LibreChatRolesAPI.get(roleName: name))
    }
}

struct EventContext: Equatable, Sendable {
    let profile: ServerProfileID
    let account: AccountID
    let role: String
    var create = false
}

extension LibreChatRepository {
    private func checkEvents(_ context: EventContext) throws {
        try Task.checkCancellation()
        guard context == eventContext, profile.id == context.profile, accountID == context.account,
              activeUserRole == context.role else { throw CancellationError() }
    }

    func readEvents<T>(_ request: APIRequest<T>, in context: EventContext) async throws -> T {
        try checkEvents(context)
        guard request.method == .get else { throw LibreChatProtocolError.invalidResponse }
        let result = try await runtime.restClient.send(request)
        try checkEvents(context)
        return result
    }

    func eventChat(_ id: String, in context: EventContext) async throws -> LibreChatDomain.Conversation {
        try checkEvents(context)
        let result = try await conversation(id: ConversationID(rawValue: id))
        try checkEvents(context)
        return result
    }
}
