import Foundation

// MARK: - Crossfade Host Conformance

extension AudioPlayerEngine: CrossfadeHost {
    var currentTime: TimeInterval {
        active.currentTime
    }

    var duration: TimeInterval {
        active.duration
    }

    var isPlaying: Bool {
        active.isPlaying
    }

    var rate: Float {
        active.rate
    }

    var volume: Float {
        active.volume
    }

    var fadeOutDuration: TimeInterval {
        crossfade.fadeOutDuration
    }

    var fadeInDuration: TimeInterval {
        crossfade.fadeInDuration
    }

    func prepareNext(_ item: PlayableItem) async throws {
        try await standby.load(item)
    }

    func beginCrossfade() {
        crossfade.begin()
    }

    func updateCrossfade(progress: Double) {
        crossfade.update(progress: progress)
    }

    func completeCrossfade() {
        crossfade.complete()
    }

    func cancelCrossfade() {
        crossfade.cancel()
    }

    func activateStandby() {
        let old = active
        active = standby
        standby = old
        active.rate = rate
        active.volume = volume
    }

    func stopStandby() {
        standby.stop()
    }

    func stopActive() {
        active.stop()
    }

    func pauseActive() {
        active.pause()
    }

    func playActive() {
        active.play()
    }

    func seekActive(to time: TimeInterval) {
        active.seek(to: time)
    }

    func transitionStateChanged(isTransitioning: Bool) {
        self.isTransitioning = isTransitioning
        // A speed change that arrived mid-transition lands now.
        if !isTransitioning {
            active.rate = rate
            standby.rate = rate
        }
    }

    func mixInProgressChanged(_ inProgress: Bool) {
        if isSmartMixInProgress != inProgress { isSmartMixInProgress = inProgress }
    }

    func transitionWindowChanged(_ window: TransitionWindow?) {
        if transitionWindow != window { transitionWindow = window }
    }

    public var videoTransitionHandler: VideoTransitionHandling? {
        get { crossfade.videoTransitionHandler }
        set { crossfade.videoTransitionHandler = newValue }
    }
}
