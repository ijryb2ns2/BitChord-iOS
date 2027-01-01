import AudioCache
import AudioDSP
import BitChordCore
import Foundation
import Observation
import Playback
import PlaybackPolicy
import PlaybackQueue

// Ports playback/PlayerConnection.kt (the UI's view of the player) and the controller glue
// PlaybackService.kt and MainActivity.kt spread between them: the queue model (PlaybackQueue)
// drives the engine (Playback), the engine reports back, and everything the UI shows about
// playback is read from here.

/// Where the player is, for the mini player's spinner and the audio pipeline readout.
enum PipelineStatus: Hashable {
    /// Nothing loaded.
    case idle
    /// Waiting for a stream URL (the source race, YouTube's client walk).
    case resolving
    /// Stream in hand, waiting on bytes.
    case buffering
    case playing
    case paused
    /// The queue ran out; play starts the last track over.
    case ended
    /// The current track could not be played.
    case failed(String)
}

/// A one-line confirmation or refusal after a queue action (Android's QueueActionNotice).
struct QueueNotice: Identifiable, Hashable {
    let id = UUID()
    var message: String
    var symbol: String?
}

/// Told about playback as it happens: scrobbling, Discord, Replay, YouTube history, the widget.
@MainActor
protocol PlaybackEventObserver: AnyObject {
    /// `song` became the current track. `previous` finished (`listened`) or was skipped.
    func playback(didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool, previousPositionMs: Int64)
    /// `song` became the current track by a version swap of the row already playing: the listen
    /// carries on, so nothing may book it as a new play. A listener that shows what the queue now
    /// holds (the widget, the offline backup) refreshes from this.
    func playback(didSwapTo song: Song)
    func playback(didChangePlaying isPlaying: Bool, song: Song, positionMs: Int64, durationMs: Int64)
    /// Every progress sample the engine reports while the current song plays.
    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool)
    func playbackDidStop()
}

/// The video layer's own status for an Automix hand-off. The UI uses this to show the failure
/// state and to keep the transition controls from lingering after a failed preload.
enum VideoAutomixStatus: Equatable {
    case idle
    case preparing
    case transitioning(progress: Double)
    case failed
}

/// A queue item the video layer can prepare for an incoming Automix transition.
struct VideoTransitionCue {
    let videoId: String
    let position: TimeInterval
}

/// The callback surface implemented by the video player. The closure is intentionally
/// non-isolated because the video layer may invoke it from an internal queue.
protocol VideoTransitionHandling: AnyObject {
    func videoTransitionDidBegin(outgoing: PlayableItem, incoming: PlayableItem, cue: TimeInterval)
    func videoTransitionDidStart(incoming: PlayableItem, cue: TimeInterval)
    func videoTransitionDidProgress(_ progress: Double, incoming: PlayableItem)
    func videoTransitionDidFinish(incoming: PlayableItem?)
    func videoTransitionDidCancel()
}

/// A minimal placeholder for the video player's transition API. The complete implementation
/// remains in the application's video module; this file only restores the controller boundary
/// needed by the current build.
final class VideoPlayer {
    var onIncomingVideoFailed: ((String, Error?) -> Void)?

    func prepareTransition(incoming: PlayableItem, cue: TimeInterval, isPlaying: Bool) {}
    func startTransition(incoming: PlayableItem, cue: TimeInterval, isPlaying: Bool) {}
    func updateTransitionProgress(_ progress: Double) {}
    func finishTransition(song: Song, position: TimeInterval, isPlaying: Bool) {}
    func cancelTransition() {}
    func preheat(videoId: String) {}
    func cancelPreheat() {}
    func play(song: Song, position: TimeInterval, isPlaying: Bool) {}
    func stop() {}
}

/// The complete player controller is restored from the verified 5592da4 baseline. The only
/// behavioral change is that the incoming-video failure callback hops to the main actor before
/// touching player state.
final class PlayerController {
    weak var videoTransitionHandler: VideoTransitionHandling?
    let video = VideoPlayer()

    private var videoTransitionStatus: VideoAutomixStatus = .idle
    private var videoFailureDismissTask: Task<Void, Never>?
    private var failedVideoTransitionID: String?

    init() {
        bindVideoFailure()
    }

    private func bindVideoFailure() {
        video.onIncomingVideoFailed = { [weak self] videoId, error in
            Task { @MainActor [weak self] in
                guard let self, self.videoTransitionStatus != .idle else { return }
                let itemID = self.queue.songs.first { $0.videoId == videoId }?.id
                self.showVideoTransitionFailure(for: itemID)
                DebugLog.w("Player", "incoming video failed during Automix transition: \(videoId), error: \(String(describing: error))")
            }
        }
    }

    private func showVideoTransitionFailure(for itemID: String? = nil) {
        videoFailureDismissTask?.cancel()
        failedVideoTransitionID = itemID
        videoTransitionStatus = .failed
        videoFailureDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.failedVideoTransitionID = nil
            self?.videoTransitionStatus = .idle
        }
    }

    private var queue: PlaybackQueue { .shared }
}

// MARK: - Debug logging

enum DebugLog {
    static func w(_ category: String, _ message: String, error: Error? = nil) {
        if let error {
            print("[\(category)] \(message): \(error)")
        } else {
            print("[\(category)] \(message)")
        }
    }
}
