import LibreChatDomain
import LibreChatProtocol
import SwiftUI
import XCTest
@testable import LibreChat

@MainActor
final class VoiceDictationTests: XCTestCase {
    func testMicrophonePolicyMapsEveryAuthorizationState() {
        XCTAssertEqual(MicrophoneAccessPolicy.decision(for: .undetermined), .requestPermission)
        XCTAssertEqual(MicrophoneAccessPolicy.decision(for: .denied), .denied)
        XCTAssertEqual(MicrophoneAccessPolicy.decision(for: .granted), .record)
    }

    func testDraftMergePreservesExistingTextAndNeverInventsContent() {
        XCTAssertEqual(
            VoiceDictationDraft.merging(existing: "Existing prompt", transcript: "  dictated words \n"),
            "Existing prompt dictated words"
        )
        XCTAssertEqual(
            VoiceDictationDraft.merging(existing: "Existing prompt\n", transcript: "dictated words"),
            "Existing prompt\ndictated words"
        )
        XCTAssertEqual(
            VoiceDictationDraft.merging(existing: "", transcript: " dictated words "),
            "dictated words"
        )
        XCTAssertNil(VoiceDictationDraft.merging(existing: "Keep me", transcript: " \n "))
    }

    func testUnsupportedServerFailsBeforeMicrophoneStarts() async {
        let repository = VoiceSpeechRepositoryDouble(
            capabilities: SpeechCapabilities(
                supportsSpeechToText: false,
                supportsTextToSpeech: true
            )
        )
        let capture = VoiceCaptureDouble()
        let model = makeModel(repository: repository, capture: capture)

        await model.start()

        let startCount = await capture.startCount()
        XCTAssertEqual(startCount, 0)
        XCTAssertEqual(
            model.phase,
            .failed(
                message: "Speech-to-text is not enabled on this LibreChat server.",
                canRetryTranscription: false,
                offersSettings: false
            )
        )
    }

    func testRecordingTranscribesOnceAndReturnsEditableText() async {
        let repository = VoiceSpeechRepositoryDouble(
            capabilities: SpeechCapabilities(
                supportsSpeechToText: true,
                supportsTextToSpeech: false,
                preferredTranscriptionLanguage: "it"
            ),
            outcomes: [.success(SpeechTranscription(text: "Ciao dal server"))]
        )
        let capture = VoiceCaptureDouble()
        let model = makeModel(repository: repository, capture: capture)

        await model.start()
        let transcript = await model.stopAndTranscribe()

        XCTAssertEqual(transcript, "Ciao dal server")
        let transcriptionCount = await repository.transcriptionCount()
        XCTAssertEqual(transcriptionCount, 1)
        let request = await repository.lastRequest()
        XCTAssertEqual(request?.language, "it")
        XCTAssertEqual(request?.mimeType, "audio/mp4")
        XCTAssertEqual(request?.audio, Data([1, 2, 3]))
    }

    func testLostResponseNeverAutomaticallyRepostsButExplicitRetryCan() async throws {
        let repository = VoiceSpeechRepositoryDouble(
            capabilities: SpeechCapabilities(
                supportsSpeechToText: true,
                supportsTextToSpeech: false
            ),
            outcomes: [
                .failure(LibreChatProtocolError.transport("lost")),
                .success(SpeechTranscription(text: "Recovered transcript")),
            ]
        )
        let model = makeModel(repository: repository, capture: VoiceCaptureDouble())

        await model.start()
        let firstTranscript = await model.stopAndTranscribe()
        let firstCount = await repository.transcriptionCount()
        XCTAssertNil(firstTranscript)
        XCTAssertEqual(firstCount, 1)
        try await Task.sleep(for: .milliseconds(50))
        let unchangedCount = await repository.transcriptionCount()
        XCTAssertEqual(unchangedCount, 1)
        let retriedTranscript = await model.retryTranscription()
        let retriedCount = await repository.transcriptionCount()
        XCTAssertEqual(retriedTranscript, "Recovered transcript")
        XCTAssertEqual(retriedCount, 2)
    }

    func testBecomingInactiveDiscardsCaptureAndDoesNotTranscribe() async {
        let repository = VoiceSpeechRepositoryDouble(
            capabilities: SpeechCapabilities(
                supportsSpeechToText: true,
                supportsTextToSpeech: false
            )
        )
        let capture = VoiceCaptureDouble()
        let model = makeModel(repository: repository, capture: capture)

        await model.start()
        await model.applicationBecameInactive()

        let cancelCount = await capture.cancelCount()
        let transcriptionCount = await repository.transcriptionCount()
        XCTAssertEqual(cancelCount, 2) // reset-before-start plus inactivity
        XCTAssertEqual(transcriptionCount, 0)
        XCTAssertEqual(
            model.phase,
            .failed(
                message: "The temporary recording was discarded when LibreChat became inactive.",
                canRetryTranscription: false,
                offersSettings: false
            )
        )
    }

    func testDismissalWhileRecorderFinishIsSuspendedNeverStartsTranscription() async {
        let repository = VoiceSpeechRepositoryDouble(
            capabilities: SpeechCapabilities(
                supportsSpeechToText: true,
                supportsTextToSpeech: false
            ),
            outcomes: [.success(SpeechTranscription(text: "Must not be used"))]
        )
        let capture = SuspendedVoiceCaptureDouble()
        let model = VoiceDictationModel(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            repository: repository,
            capture: capture,
            onUnauthorized: {}
        )

        await model.start()
        let stopTask = Task { await model.stopAndTranscribe() }
        await capture.waitUntilFinishIsSuspended()
        model.invalidatePendingWork()
        await model.cancel()
        await capture.resumeFinish()

        let transcript = await stopTask.value
        let transcriptionCount = await repository.transcriptionCount()
        XCTAssertNil(transcript)
        XCTAssertEqual(transcriptionCount, 0)
    }

    func testProcessWideAudioSessionLeaseRejectsCompetingCapture() async throws {
        let coordinator = AppAudioSessionCoordinator(
            managesSystemAudioSession: false
        )
        let first = AppAudioActivityID()
        let second = AppAudioActivityID()

        try await coordinator.activate(for: first, mode: .recording)
        do {
            try await coordinator.activate(for: second, mode: .spokenPlayback)
            XCTFail("A second scene must not take the process-wide microphone lease")
        } catch {
            XCTAssertEqual(error as? AppAudioSessionError, .activityInUse)
        }

        await coordinator.deactivate(for: second)
        do {
            try await coordinator.activate(for: second, mode: .spokenPlayback)
            XCTFail("A foreign release must not clear the current microphone owner")
        } catch {
            XCTAssertEqual(error as? AppAudioSessionError, .activityInUse)
        }

        await coordinator.deactivate(for: first)
        try await coordinator.activate(for: second, mode: .spokenPlayback)
        try await coordinator.reactivateIfOwned(by: second, mode: .spokenPlayback)
        await coordinator.deactivate(for: second)
    }

    func testInactivityWhilePreparingDoesNotDiscardPermissionPromptButBackgroundDoes() {
        XCTAssertFalse(VoiceDictationModel.shouldDiscardCapture(for: .preparing, scenePhase: .inactive))
        XCTAssertTrue(VoiceDictationModel.shouldDiscardCapture(for: .preparing, scenePhase: .background))
        XCTAssertTrue(VoiceDictationModel.shouldDiscardCapture(for: .recording, scenePhase: .inactive))
        XCTAssertTrue(VoiceDictationModel.shouldDiscardCapture(for: .interrupted(reachedDurationLimit: false), scenePhase: .inactive))
        XCTAssertTrue(VoiceDictationModel.shouldDiscardCapture(for: .transcribing, scenePhase: .inactive))
        XCTAssertFalse(VoiceDictationModel.shouldDiscardCapture(
            for: .failed(message: "Off", canRetryTranscription: false, offersSettings: true),
            scenePhase: .inactive
        ))
    }

    func testWhitespaceOnlyTranscriptReportsNoSpeechInsteadOfSilentSuccess() async {
        let repository = VoiceSpeechRepositoryDouble(
            capabilities: SpeechCapabilities(
                supportsSpeechToText: true,
                supportsTextToSpeech: false
            ),
            outcomes: [.success(SpeechTranscription(text: "   \n  "))]
        )
        let model = makeModel(repository: repository, capture: VoiceCaptureDouble())

        await model.start()
        let transcript = await model.stopAndTranscribe()

        XCTAssertNil(transcript)
        XCTAssertEqual(
            model.phase,
            .failed(
                message: "No speech was heard in that recording.",
                canRetryTranscription: false,
                offersSettings: false
            )
        )
    }

    func testDoubleStopAndTranscribeFinishesCaptureOnlyOnce() async {
        let repository = VoiceSpeechRepositoryDouble(
            capabilities: SpeechCapabilities(
                supportsSpeechToText: true,
                supportsTextToSpeech: false
            ),
            outcomes: [.success(SpeechTranscription(text: "First"))]
        )
        let capture = SuspendedVoiceCaptureDouble()
        let model = VoiceDictationModel(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            repository: repository,
            capture: capture,
            onUnauthorized: {}
        )

        await model.start()
        let firstStop = Task { await model.stopAndTranscribe() }
        await capture.waitUntilFinishIsSuspended()
        XCTAssertEqual(model.phase, .transcribing)
        let secondTranscript = await model.stopAndTranscribe()
        XCTAssertNil(secondTranscript)
        await capture.resumeFinish()

        let firstTranscript = await firstStop.value
        XCTAssertEqual(firstTranscript, "First")
        let transcriptionCount = await repository.transcriptionCount()
        XCTAssertEqual(transcriptionCount, 1)
    }

    func testStartFailureWithNoNetworkExplainsConnectionWithoutClaimingRecordingWasSent() async {
        let repository = VoiceSpeechRepositoryDouble(
            capabilitiesResult: .failure(LibreChatProtocolError.transport("offline"))
        )
        let capture = VoiceCaptureDouble()
        let model = makeModel(repository: repository, capture: capture)

        await model.start()

        let startCount = await capture.startCount()
        XCTAssertEqual(startCount, 0)
        XCTAssertEqual(
            model.phase,
            .failed(
                message: "Could not reach the server. Check your connection and try again.",
                canRetryTranscription: false,
                offersSettings: false
            )
        )
    }

    func testPermissionDeniedOffersSettingsAndStartsAfterPermissionGrant() async {
        let repository = VoiceSpeechRepositoryDouble(
            capabilities: SpeechCapabilities(
                supportsSpeechToText: true,
                supportsTextToSpeech: false
            )
        )
        let capture = VoiceCaptureDouble(startOutcomes: [.failure(VoiceCaptureError.permissionDenied), .success(())])
        let model = makeModel(repository: repository, capture: capture)

        await model.start()
        XCTAssertEqual(
            model.phase,
            .failed(
                message: "Allow microphone access in Settings to dictate a message.",
                canRetryTranscription: false,
                offersSettings: true
            )
        )

        await model.start()
        XCTAssertEqual(model.phase, .recording)
        await model.cancel()
    }

    func testInterruptedRecordingTranscribesCapturedAudioOrDiscardsOnCancel() async throws {
        let repository = VoiceSpeechRepositoryDouble(
            capabilities: SpeechCapabilities(
                supportsSpeechToText: true,
                supportsTextToSpeech: false
            ),
            outcomes: [.success(SpeechTranscription(text: "Before the call"))]
        )
        let capture = VoiceCaptureDouble(
            statusResult: VoiceCaptureStatus(
                elapsed: 2.0,
                state: .stoppedUnexpectedly(reachedDurationLimit: false)
            )
        )
        let model = makeModel(repository: repository, capture: capture)

        await model.start()
        for _ in 0..<20 where model.phase != .interrupted(reachedDurationLimit: false) {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(model.phase, .interrupted(reachedDurationLimit: false))

        let transcript = await model.stopAndTranscribe()
        XCTAssertEqual(transcript, "Before the call")
        let firstCount = await repository.transcriptionCount()
        XCTAssertEqual(firstCount, 1)

        // Starting again and cancelling after interruption discards without transcribing.
        await model.start()
        for _ in 0..<20 where model.phase != .interrupted(reachedDurationLimit: false) {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(model.phase, .interrupted(reachedDurationLimit: false))
        await model.cancel()
        let secondCount = await repository.transcriptionCount()
        XCTAssertEqual(secondCount, 1)
    }

    func testBackgroundWhilePreparingFailsCleanlyAndLockedStartRetriesAfterUnlock() async {
        let repository = VoiceSpeechRepositoryDouble(
            capabilities: SpeechCapabilities(
                supportsSpeechToText: true,
                supportsTextToSpeech: false
            )
        )
        let suspendedCapture = SuspendedStartVoiceCaptureDouble()
        let bgModel = VoiceDictationModel(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            repository: repository,
            capture: suspendedCapture,
            onUnauthorized: {}
        )

        // Backgrounding while start() is suspended inside capture.start() must
        // cancel the late-returning capture and leave a retryable failure.
        let startTask = Task { await bgModel.start() }
        await suspendedCapture.waitUntilStartIsSuspended()
        bgModel.invalidatePendingWork()
        await bgModel.applicationBecameInactive(discardingPreparing: true)
        await suspendedCapture.resumeStart()
        await startTask.value

        let lateCancels = await suspendedCapture.cancelledSessionCount()
        XCTAssertEqual(lateCancels, 1)
        XCTAssertEqual(
            bgModel.phase,
            .failed(
                message: "Microphone setup stopped when LibreChat moved to the background.",
                canRetryTranscription: false,
                offersSettings: false
            )
        )

        // Becoming inactive before capture.start() (for example Control Center
        // during speechCapabilities) must not start recording, and must auto-retry
        // once active again.
        let preCapture = VoiceCaptureDouble()
        let preModel = makeModel(repository: repository, capture: preCapture)
        let preActivity = LiveSceneActivity(isActive: false)
        preModel.sceneActivity = preActivity
        await preModel.start()
        let preStarts = await preCapture.startCount()
        XCTAssertEqual(preStarts, 0)
        XCTAssertEqual(
            preModel.phase,
            .failed(
                message: "The temporary recording was discarded when LibreChat became inactive.",
                canRetryTranscription: false,
                offersSettings: false
            )
        )
        preActivity.isActive = true
        await preModel.resumeIfNeededOnSceneActive()
        XCTAssertEqual(preModel.phase, .recording)
        await preModel.cancel()

        // Completing capture.start() while inactive or behind App Lock must
        // cancel the recorder immediately, then auto-start once active again.
        let postCapture = SuspendedStartVoiceCaptureDouble()
        let model = VoiceDictationModel(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            repository: repository,
            capture: postCapture,
            onUnauthorized: {}
        )
        let activity = LiveSceneActivity(isActive: true)
        model.sceneActivity = activity
        let postStartTask = Task { await model.start() }
        await postCapture.waitUntilStartIsSuspended()
        activity.isActive = false
        await postCapture.resumeStart()
        await postStartTask.value

        let cancelledSessions = await postCapture.cancelledSessionCount()
        XCTAssertEqual(cancelledSessions, 1)
        XCTAssertEqual(
            model.phase,
            .failed(
                message: "The temporary recording was discarded when LibreChat became inactive.",
                canRetryTranscription: false,
                offersSettings: false
            )
        )

        activity.isActive = true
        let retryTask = Task { await model.resumeIfNeededOnSceneActive() }
        await postCapture.waitUntilStartIsSuspended()
        await postCapture.resumeStart()
        await retryTask.value
        XCTAssertEqual(model.phase, .recording)
        await model.cancel()

        // Leaving to the background after an inactive start clears pending auto-retry.
        activity.isActive = false
        await model.start()
        model.clearPendingAutoRetry()
        activity.isActive = true
        await model.resumeIfNeededOnSceneActive()
        XCTAssertNotEqual(model.phase, .recording)
    }

    private func makeModel(
        repository: VoiceSpeechRepositoryDouble,
        capture: VoiceCaptureDouble
    ) -> VoiceDictationModel {
        VoiceDictationModel(
            profileID: ServerProfileID(rawValue: "profile"),
            accountID: AccountID(rawValue: "account"),
            repository: repository,
            capture: capture,
            onUnauthorized: {}
        )
    }
}

private actor VoiceSpeechRepositoryDouble: SpeechTranscriptionRepository {
    private let capabilitiesResult: Result<SpeechCapabilities, Error>
    private var outcomes: [Result<SpeechTranscription, Error>]
    private var requests: [SpeechTranscriptionRequest] = []

    init(
        capabilities: SpeechCapabilities,
        outcomes: [Result<SpeechTranscription, Error>] = []
    ) {
        self.capabilitiesResult = .success(capabilities)
        self.outcomes = outcomes
    }

    init(
        capabilitiesResult: Result<SpeechCapabilities, Error>,
        outcomes: [Result<SpeechTranscription, Error>] = []
    ) {
        self.capabilitiesResult = capabilitiesResult
        self.outcomes = outcomes
    }

    func speechCapabilities() async throws -> SpeechCapabilities { try capabilitiesResult.get() }

    func transcribe(_ request: SpeechTranscriptionRequest) async throws -> SpeechTranscription {
        requests.append(request)
        guard !outcomes.isEmpty else {
            throw LibreChatProtocolError.invalidResponse
        }
        return try outcomes.removeFirst().get()
    }

    func transcriptionCount() -> Int { requests.count }
    func lastRequest() -> SpeechTranscriptionRequest? { requests.last }
}

private actor VoiceCaptureDouble: VoiceCaptureServicing {
    private let id = VoiceCaptureID(
        rawValue: UUID(uuidString: "00000000-0000-0000-0000-000000000123")!
    )
    private var startOutcomes: [Result<Void, Error>]
    private let statusResult: VoiceCaptureStatus
    private var starts = 0
    private var cancels = 0
    private var cancelledSessions = 0

    init(
        startOutcomes: [Result<Void, Error>] = [],
        statusResult: VoiceCaptureStatus = VoiceCaptureStatus(elapsed: 1, state: .recording)
    ) {
        self.startOutcomes = startOutcomes
        self.statusResult = statusResult
    }

    func start() async throws -> VoiceCaptureID {
        starts += 1
        if !startOutcomes.isEmpty {
            try startOutcomes.removeFirst().get()
        }
        return id
    }

    func status(for id: VoiceCaptureID) async throws -> VoiceCaptureStatus {
        statusResult
    }

    func finish(_ id: VoiceCaptureID) async throws -> CapturedVoiceAudio {
        CapturedVoiceAudio(
            data: Data([1, 2, 3]),
            filename: "voice-test.m4a",
            mimeType: "audio/mp4",
            duration: 1
        )
    }

    func cancel(_ id: VoiceCaptureID?) async {
        cancels += 1
        if id != nil { cancelledSessions += 1 }
    }
    func startCount() -> Int { starts }
    func cancelCount() -> Int { cancels }
    func cancelledSessionCount() -> Int { cancelledSessions }
}

private actor SuspendedVoiceCaptureDouble: VoiceCaptureServicing {
    private let id = VoiceCaptureID(
        rawValue: UUID(uuidString: "00000000-0000-0000-0000-000000000456")!
    )
    private var finishContinuation: CheckedContinuation<CapturedVoiceAudio, Never>?

    func start() async throws -> VoiceCaptureID { id }

    func status(for id: VoiceCaptureID) async throws -> VoiceCaptureStatus {
        VoiceCaptureStatus(elapsed: 1, state: .recording)
    }

    func finish(_ id: VoiceCaptureID) async throws -> CapturedVoiceAudio {
        await withCheckedContinuation { continuation in
            finishContinuation = continuation
        }
    }

    func cancel(_ id: VoiceCaptureID?) async {}

    func waitUntilFinishIsSuspended() async {
        while finishContinuation == nil {
            await Task.yield()
        }
    }

    func resumeFinish() {
        finishContinuation?.resume(returning: CapturedVoiceAudio(
            data: Data([4, 5, 6]),
            filename: "voice-race.m4a",
            mimeType: "audio/mp4",
            duration: 1
        ))
        finishContinuation = nil
    }
}

private actor SuspendedStartVoiceCaptureDouble: VoiceCaptureServicing {
    private let id = VoiceCaptureID(
        rawValue: UUID(uuidString: "00000000-0000-0000-0000-000000000789")!
    )
    private var startContinuation: CheckedContinuation<VoiceCaptureID, Never>?
    private var cancelledSessions = 0

    func start() async throws -> VoiceCaptureID {
        await withCheckedContinuation { continuation in
            startContinuation = continuation
        }
    }

    func status(for id: VoiceCaptureID) async throws -> VoiceCaptureStatus {
        VoiceCaptureStatus(elapsed: 1, state: .recording)
    }

    func finish(_ id: VoiceCaptureID) async throws -> CapturedVoiceAudio {
        CapturedVoiceAudio(
            data: Data([7, 8, 9]),
            filename: "voice-bg.m4a",
            mimeType: "audio/mp4",
            duration: 1
        )
    }

    func cancel(_ id: VoiceCaptureID?) async {
        if id != nil { cancelledSessions += 1 }
    }

    func waitUntilStartIsSuspended() async {
        while startContinuation == nil {
            await Task.yield()
        }
    }

    func resumeStart() {
        startContinuation?.resume(returning: id)
        startContinuation = nil
    }

    func cancelledSessionCount() -> Int { cancelledSessions }
}
