import AVFoundation
import Foundation

public extension AudioPlayerEngine {
    /// The crossfade controller's public surface, for callers that only need transport state.
    var crossfade: CrossfadeController { _crossfade }

    var crossfadeDuration: TimeInterval {
        get { _crossfade.duration }
        set { _crossfade.duration = newValue }
    }

    var crossfadeEnabled: Bool {
        get { _crossfade.enabled }
        set { _crossfade.enabled = newValue }
    }

    var videoTransitionHandler: VideoTransitionHandling? {
        get { _crossfade.videoTransitionHandler }
        set { _crossfade.videoTransitionHandler = newValue }
    }

    var isCrossfading: Bool { _crossfade.isCrossfading }
    var crossfadeProgress: Double { _crossfade.progress }
    var pendingCrossfadeItem: PlayableItem? { _crossfade.pendingItem }

    func startCrossfade(to item: PlayableItem, duration: TimeInterval? = nil) {
        _crossfade.start(to: item, duration: duration)
    }

    func cancelCrossfade() {
        _crossfade.cancel()
    }

    func finishCrossfade() {
        _crossfade.finish()
    }

    func setCrossfadeProgress(_ progress: Double) {
        _crossfade.setProgress(progress)
    }
}
