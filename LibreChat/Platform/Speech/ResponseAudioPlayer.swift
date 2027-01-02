import AVFoundation
import Foundation
import LibreChatDomain

struct ResponseAudioPlaybackID: Hashable, Sendable {
    let rawValue: UUID

    init(rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }
}

enum ResponseAudioPlaybackState: Equatable, Sendable {
    case playing
    case paused
    case interrupted
    case completed
}

struct ResponseAudioPlaybackStatus: Equatable, Sendable {
    let state: ResponseAudioPlaybackState
    let elapsed: TimeInterval
    let duration: TimeInterval
}

enum ResponseAudioPlayerError: LocalizedError, Equatable, Sendable {
    case audioInUse
    case couldNotPlay
    case invalidSession

    var errorDescription: String? {
        switch self {
        case .audioInUse:
            "Another LibreChat window is already recording or reading aloud."
        case .couldNotPlay:
            "LibreChat returned audio this device could not play."
        case .invalidSession:
            "That read-aloud session is no longer available."
        }
    }
}

protocol ResponseAudioPlaybackServicing: Sendable {
    func play(_ audio: SynthesizedSpeechAudio, rate: Double) async throws -> ResponseAudioPlaybackID
    func status(for id: ResponseAudioPlaybackID) async throws -> ResponseAudioPlaybackStatus
    func pause(_ id: ResponseAudioPlaybackID) async throws
    func resume(_ id: ResponseAudioPlaybackID) async throws
    func stop(_ id: ResponseAudioPlaybackID?) async
}

private nonisolated final class PlaybackCompletionObserver: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var finishedSuccessfully = false
    private var decodeFailed = false

    var didFinishSuccessfully: Bool {
        lock.withLock { finishedSuccessfully }
    }

    var didFailDecoding: Bool {
        lock.withLock { decodeFailed }
    }

    func reset() {
        lock.withLock {
            finishedSuccessfully = false
            decodeFailed = false
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        lock.withLock {
            finishedSuccessfully = flag
            if !flag { decodeFailed = true }
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        lock.withLock {
            decodeFailed = true
        }
    }
}

/// Owns one foreground-only response playback session. The shared audio
/// coordinator prevents another scene's recorder or player from silently
/// reconfiguring the process-global AVAudioSession.
actor ResponseAudioPlayer: ResponseAudioPlaybackServicing {
    private struct ActivePlayback {
        let id: ResponseAudioPlaybackID
        let audioActivityID: AppAudioActivityID
        let player: AVAudioPlayer
        let observer: PlaybackCompletionObserver
        var isPausedByUser: Bool
    }

    private let audioSessionCoordinator: AppAudioSessionCoordinator
    private var active: ActivePlayback?

    init(audioSessionCoordinator: AppAudioSessionCoordinator = .shared) {
        self.audioSessionCoordinator = audioSessionCoordinator
    }

    func play(
        _ audio: SynthesizedSpeechAudio,
        rate: Double
    ) async throws -> ResponseAudioPlaybackID {
        if let active { await stop(active.id) }
        let id = ResponseAudioPlaybackID()
        let audioActivityID = AppAudioActivityID(rawValue: id.rawValue)
        do {
            try await audioSessionCoordinator.activate(
                for: audioActivityID,
                mode: .spokenPlayback
            )
        } catch AppAudioSessionError.activityInUse {
            throw ResponseAudioPlayerError.audioInUse
        } catch {
            throw ResponseAudioPlayerError.couldNotPlay
        }

        do {
            let player = try AVAudioPlayer(data: audio.data)
            let observer = PlaybackCompletionObserver()
            player.delegate = observer
            player.enableRate = true
            player.rate = Float(min(max(rate, 0.25), 4))
            guard player.prepareToPlay(),
                  player.duration.isFinite,
                  player.duration > 0,
                  player.play() else {
                player.delegate = nil
                throw ResponseAudioPlayerError.couldNotPlay
            }
            active = ActivePlayback(
                id: id,
                audioActivityID: audioActivityID,
                player: player,
                observer: observer,
                isPausedByUser: false
            )
            return id
        } catch {
            await audioSessionCoordinator.deactivate(for: audioActivityID)
            if let playerError = error as? ResponseAudioPlayerError { throw playerError }
            throw ResponseAudioPlayerError.couldNotPlay
        }
    }

    func status(for id: ResponseAudioPlaybackID) async throws -> ResponseAudioPlaybackStatus {
        guard let active, active.id == id else {
            throw ResponseAudioPlayerError.invalidSession
        }
        let elapsed = max(0, active.player.currentTime)
        let duration = max(0, active.player.duration)
        if active.player.isPlaying {
            return ResponseAudioPlaybackStatus(
                state: .playing,
                elapsed: elapsed,
                duration: duration
            )
        }
        if active.observer.didFinishSuccessfully {
            await stop(id)
            return ResponseAudioPlaybackStatus(
                state: .completed,
                elapsed: duration,
                duration: duration
            )
        }
        if active.observer.didFailDecoding {
            await stop(id)
            throw ResponseAudioPlayerError.couldNotPlay
        }
        if active.isPausedByUser {
            return ResponseAudioPlaybackStatus(
                state: .paused,
                elapsed: elapsed,
                duration: duration
            )
        }
        if duration > 0, elapsed >= duration - 0.05 {
            await stop(id)
            return ResponseAudioPlaybackStatus(
                state: .completed,
                elapsed: duration,
                duration: duration
            )
        }
        // AVAudioPlayer resets currentTime to 0 before posting
        // audioPlayerDidFinishPlaying(_:successfully:); yield briefly so a poll
        // in that narrow window does not misclassify natural completion.
        if elapsed == 0 {
            try await Task.sleep(for: .milliseconds(30))
            guard let refreshed = self.active, refreshed.id == id else {
                throw ResponseAudioPlayerError.invalidSession
            }
            if refreshed.player.isPlaying {
                return ResponseAudioPlaybackStatus(
                    state: .playing,
                    elapsed: max(0, refreshed.player.currentTime),
                    duration: max(0, refreshed.player.duration)
                )
            }
            if refreshed.observer.didFinishSuccessfully {
                await stop(id)
                return ResponseAudioPlaybackStatus(
                    state: .completed,
                    elapsed: duration,
                    duration: duration
                )
            }
            if refreshed.observer.didFailDecoding {
                await stop(id)
                throw ResponseAudioPlayerError.couldNotPlay
            }
            if refreshed.isPausedByUser {
                return ResponseAudioPlaybackStatus(
                    state: .paused,
                    elapsed: max(0, refreshed.player.currentTime),
                    duration: max(0, refreshed.player.duration)
                )
            }
        }
        return ResponseAudioPlaybackStatus(
            state: .interrupted,
            elapsed: elapsed,
            duration: duration
        )
    }

    func pause(_ id: ResponseAudioPlaybackID) throws {
        guard var active, active.id == id else {
            throw ResponseAudioPlayerError.invalidSession
        }
        active.player.pause()
        active.isPausedByUser = true
        self.active = active
    }

    func resume(_ id: ResponseAudioPlaybackID) async throws {
        guard let active, active.id == id else {
            throw ResponseAudioPlayerError.invalidSession
        }
        let audioActivityID = active.audioActivityID
        do {
            try await audioSessionCoordinator.reactivateIfOwned(
                by: audioActivityID,
                mode: .spokenPlayback
            )
        } catch {
            guard self.active?.id == id else {
                throw ResponseAudioPlayerError.invalidSession
            }
            throw ResponseAudioPlayerError.couldNotPlay
        }
        guard var current = self.active, current.id == id else {
            throw ResponseAudioPlayerError.invalidSession
        }
        current.isPausedByUser = false
        current.observer.reset()
        guard current.player.play() else {
            throw ResponseAudioPlayerError.couldNotPlay
        }
        self.active = current
    }

    func stop(_ id: ResponseAudioPlaybackID?) async {
        guard let active, id == nil || active.id == id else { return }
        active.player.delegate = nil
        active.player.stop()
        self.active = nil
        await audioSessionCoordinator.deactivate(for: active.audioActivityID)
    }
}
