import Foundation

// MARK: - CrossfadeHost

extension AudioPlayerEngine: CrossfadeHost {
    var currentPlayableItem: PlayableItem? { currentItem }
    var upcomingPlayableItem: PlayableItem? { upcomingItem }

    var isCrossfading: Bool {
        crossfade.isTransitioning
    }

    var activeDeck: AudioDeck? {
        crossfade.activeDeck
    }

    var standbyDeck: AudioDeck? {
        crossfade.standbyDeck
    }

    var crossfadeDurationValue: TimeInterval {
        crossfade.duration
    }

    var isSmartMixEnabled: Bool {
        automixEnabled
    }

    var currentTime: TimeInterval {
        activeDeck?.currentTime ?? 0
    }

    var duration: TimeInterval {
        activeDeck?.duration ?? 0
    }

    var rate: Float {
        activeDeck?.rate ?? 1
    }

    var isPlaying: Bool {
        activeDeck?.isPlaying ?? false
    }

    func loadStandby(_ item: PlayableItem, at time: TimeInterval, duration: TimeInterval) async throws {
        try await standbyDeck?.load(item, at: time, duration: duration)
    }

    func startStandby(at time: TimeInterval) {
        standbyDeck?.play(at: time)
    }

    func setStandbyRate(_ rate: Float) {
        standbyDeck?.rate = rate
    }

    func setActiveRate(_ rate: Float) {
        activeDeck?.rate = rate
    }

    func setActiveVolume(_ volume: Float) {
        activeDeck?.volume = volume
    }

    func setStandbyVolume(_ volume: Float) {
        standbyDeck?.volume = volume
    }

    func pauseActive() {
        activeDeck?.pause()
    }

    func pauseStandby() {
        standbyDeck?.pause()
    }

    func stopStandby() {
        standbyDeck?.stop()
    }

    func swapDecks() {
        crossfade.swapDecks()
    }

    func notifyItemChanged(_ item: PlayableItem) {
        currentItem = item
        upcomingItem = nil
    }

    func notifyUpcomingChanged(_ item: PlayableItem?) {
        upcomingItem = item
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
