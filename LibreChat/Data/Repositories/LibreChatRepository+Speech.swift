import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func speechCapabilities() async throws -> SpeechCapabilities {
        guard accountID != nil else { throw LibreChatProtocolError.unauthorized }
        return try await runtime.restClient.send(
            LibreChatSpeechAPI.configuration()
        ).domainModel()
    }

    func transcribe(_ request: SpeechTranscriptionRequest) async throws -> SpeechTranscription {
        guard request.profileID == profile.id,
              request.accountID == accountID else {
            throw LibreChatProtocolError.unauthorized
        }
        let apiRequest = try LibreChatSpeechAPI.transcribe(request)
        return try await runtime.restClient.send(apiRequest).domainModel()
    }

    func speechSynthesisVoices() async throws -> [SpeechSynthesisVoice] {
        guard accountID != nil else { throw LibreChatProtocolError.unauthorized }
        let values = try await runtime.restClient.send(LibreChatSpeechAPI.voices())
        return LibreChatSpeechAPI.synthesisVoices(from: values)
    }

    func speechSynthesisVoicePreference() async throws -> SpeechSynthesisVoicePreference? {
        guard let accountID else { throw LibreChatProtocolError.unauthorized }
        return try await cache.speechSynthesisVoicePreference(
            profileID: profile.id,
            accountID: accountID
        )
    }

    func setSpeechSynthesisVoicePreference(
        _ preference: SpeechSynthesisVoicePreference
    ) async throws {
        guard let accountID else { throw LibreChatProtocolError.unauthorized }
        try await cache.saveSpeechSynthesisVoicePreference(
            preference,
            profileID: profile.id,
            accountID: accountID
        )
    }

    func synthesizeSpeech(
        _ request: SpeechSynthesisRequest
    ) async throws -> SynthesizedSpeechAudio {
        guard request.profileID == profile.id,
              request.accountID == accountID else {
            throw LibreChatProtocolError.unauthorized
        }
        let apiRequest = try LibreChatSpeechAPI.synthesize(request)
        let response = try await runtime.restClient.rawResponse(
            method: apiRequest.method,
            path: apiRequest.path,
            pathComponents: apiRequest.pathComponents,
            queryItems: apiRequest.queryItems,
            headers: apiRequest.headers,
            body: apiRequest.body,
            authorized: true,
            retryPolicy: apiRequest.retryPolicy
        )
        return try LibreChatSpeechAPI.synthesisAudio(from: response)
    }
}
