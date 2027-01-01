e order ids were first held in, so the bound drops the oldest first.
    @ObservationIgnored private var heldStreamOrder: [String] = []
    /// Where the engine's last failure left the playhead, by engine item id: a fallback to YouTube
    /// picks up there.
    @ObservationIgnored private var failedAt: (itemID: String, position: TimeInterval)?
    /// How many resolved-but-not-yet-current streams to keep. Two decks preload at most a couple of
    /// items; a handful covers a rapid skip through the queue.
    private static let heldStreamLimit = 8

    init(
        engine: AudioPlayerEngine,
        queue: PlaybackQueueController,
        settings: AppSettings,
        sources: PlaybackSourceFactory,
        video: VideoPlaybackCoordinator? = nil,
        likeState: LikeState,
        processors: [AudioDSPProcessor] = []
    ) {
        self.engine = engine
        self.queue = queue
        self.settings = settings
        self.sources = sources
        self.video = video ?? VideoPlaybackCoordinator(resolver: NullVideoStreamResolver())
        self.likeState = likeState
        self.processors = processors
        queue.queueLabel = L10n.queue
        queue.onCurrentItemChange = { [weak self] change in self?.queueDidChangeItem(change) }
        engine.delegate = self
        engine.sourceRecovery = { [weak self, sources] item, reason in
            if let self, await self.fellBackToYouTube(item, reason: reason) { return nil }
            return await sources.recoveredSource(for: item, reason: reason)
        }
        sources.onResolved = { [weak self] itemID, stream in self?.streamResolved(itemID: itemID, stream: stream) }
        sources.onOpenedFromDisk = { [weak self] itemID in self?.openedFromDisk(itemID: itemID) }
        sources.onLoudness = { [weak self] videoId in
            guard let self else { return }
            for processor in self.processors { processor.loudnessArrived(forTrack: videoId) }
            // A lossless copy that began with no figure plays with no tap: this gives it one.
            self.engine.audioProcessingDidChange()
        }
        bindSettings()
        bindQueue()
        bindMusicOnlyConversion()
        engine.videoTransitionHandler = self
        self.video.onIncomingVideoFailed = { [weak self] videoId, error in
            Task { @MainActor [weak self] in
                guard let self, self.videoTransitionStatus != .idle else { return }
                let itemID = self.queue.songs.first { $0.videoId == videoId }?.id
                self.showVideoTransitionFailure(for: itemID)
                DebugLog.w("Player", "incoming video failed during Automix transition: \(videoId), error: \(String(describing: error))")
            }
        }
    }

    // MARK: - What the UI reads

    var queueState: PlaybackQueueState { queue.state }
    var currentSong: Song? { queue.currentSong }
    var currentIndex: Int { queue.state.currentIndex }
    var songs: [Song] { queue.state.songs }
    var hasNext: Bool { queue.state.hasNext }
    var hasPrevious: Bool { queue.state.hasPrevious }
    var isPlaying: Bool { engine.isPlaying }
    /// What the play/pause button shows: true while buffering towards play.
    var playWhenReady: Bool { engine.playWhenReady }
    var isBuffering: Bool { engine.isBuffering }
    /// Seconds into the current track. Read it only where a scrubber is drawn: it changes four
    /// times a second.
    var position: TimeInterval { engine.position }
    /// The decoder's length once known, else the catalogue's; 0 when unknown.
    var duration: TimeInterval {
        if engine.duration > 0 { return engine.duration }
        return TimeInterval(currentSong?.durationMillis ?? 0) / 1_000
    }
    /// How long the copy playing is, for the lyrics to be matched against: its source's catalogue
    /// figure when it states one, since a decoder can be a second or more off it; else
    /// ``duration``. Nil while a copy is opening and not yet known.
    var copyDuration: TimeInterval? {
        if let seconds = currentStream?.durationSeconds, seconds > 0 { return TimeInterval(seconds) }
        return currentStream == nil && !isLocalItem ? nil : duration
    }
    var shuffleEnabled: Bool { queue.state.shuffleEnabled }
    var repeatMode: RepeatMode { queue.state.repeatMode }
    var isAutoplayEnabled: Bool { queue.isAutoplayEnabled }
    /// A Listen Together host holds the controls.
    var controlsLocked: Bool { queue.controlsLocked }
    var sections: QueueSections { QueueSections(queue: queue.state.songs, currentIndex: queue.state.currentIndex, showHistory: settings.showQueueHistory) }

    /// The caption above the artwork: "Played by …", "Playing … Radio", "Playing from …".
    var playingFrom: PlaybackOrigin? {
        guard let song = currentSong else { return nil }
        return PlaybackOrigin.of(song, playedBy: playedBy?(song), queueLabel: queue.queueLabel)
    }

    /// Where tapping "Playing from" goes back to.
    var playingFromSource: QueueSource? { queue.playingFrom }

    /// The source's own claim about the stream (codec, bitrate, sample rate).
    var streamFormat: StreamFormat? { currentStream?.format }
    /// Who supplied the copy playing when nothing resolved for it: YouTube, for its own copy whole
    /// off the disk. A source's copy on disk doesn't record which source it came from.
    var sourceOnDisk: String? {
        guard let song = currentSong, sources.playingFromCache(for: song.videoId),
              sources.playingCacheKey(for: song.videoId) == .youtube(videoId: song.videoId) else { return nil }
        return "YouTube"
    }
    /// What the decoder and access log measured (stats for nerds).
    var stats: PlaybackStats? { engine.stats }
    /// How the audio reaches the output: through the DSP tap, bit-transparent, or passed through
    /// for spatial rendering.
    var signalPath: PlaybackSignalPath? { engine.signalPath }
    var sleepTimer: SleepTimerState? { engine.sleepTimer }
    var speed: Float { engine.rate }
    var isTransitioning: Bool { engine.isTransitioning }
    /// Karaoke is only available while the current source is routed through the DSP tap.
    var isPureAudioProcessingBypassed: Bool {
        signalPath != .processed && signalPath != .bitTransparent
    }
    /// Where Automix's analysis of the playing pair stands (analysing / analysed / failed…)
    /// and what the planner decided, for stats for nerds. Nil until Automix is first asked.
    var automixPair: AutomixPairStatus? {
        guard let pair = automix?.pairStatus, pair.currentId == currentSong?.videoId else { return nil }
        return pair
    }
    /// The Automix window on the scrubber (fractions of the track), once both sides are measured.
    var transitionWindow: TransitionWindow? { engine.transitionWindow }
    /// The playing track's quality upgrade, for the Now Playing badge ("Upgrading quality"). Nil
    /// when nothing is being or was upgraded for it.
    var qualityUpgrade: QualityUpgradeStatus? {
        guard let status = qualityUpgrades?.status, status.videoId == currentSong?.videoId else { return nil }
        return status
    }
    var isSmartMixInProgress: Bool { engine.isSmartMixInProgress }
    var videoAutomixStatus: VideoAutomixStatus { videoTransitionStatus }

    var pipelineStatus: PipelineStatus {
        guard currentSong != nil, engine.currentItem != nil else { return .idle }
        if let error = engine.lastError, !engine.isPlaying, engine.lastError?.itemID == engine.currentItem?.id {
            return .failed(error.message)
        }
        if engine.hasEnded { return .ended }
        if engine.isPlaying { return .playing }
        if engine.isBuffering { return currentStream == nil && !isLocalItem ? .resolving : .buffering }
        return .paused
    }

    private var isLocalItem: Bool {
        guard let song = currentSong else { return false }
        return PlaybackSourceFactory.localFileURL(of: song) != nil || sources.savedFile(song) != nil
    }

    /// The like status of `song` (the current track by default), as this device last knew it.
    func likeStatus(of song: Song? = nil) -> LikeStatus {
        guard let song = song ?? currentSong else { return .indifferent }
        return likeState.status(for: song.videoId) ?? .indifferent
    }

    // MARK: - Starting playback

    /// Plays `songs` (an album, playlist, artist's songs, history…) from `startAt`, with the rest of
    /// the list around it as context. `source` names where it was started, for "Playing from".
    @discardableResult
    func play(_ songs: [Song], startAt index: Int = 0, source: QueueSource? = nil) -> QueueEditResult {
        // A Spotify page lists tracks not yet found on YouTube Music (or never found); those can't
        // be queued, so the rest play in their order, and choosing one plays nothing
        // (MainActivity's `playFrom`).
        if songs.indices.contains(index), songs[index].isUnresolvedSpotify { return .ignored }
        let skipped = songs.prefix(max(index, 0)).filter(\.isUnresolvedSpotify).count
        let songs = songs.playable
        guard !songs.isEmpty else { return .ignored }
        let index = index - skipped
        let result: QueueEditResult
        if let source {
            result = queue.playFrom(songs, index: index, source: source)
        } else {
            result = queue.play(songs, index: index)
        }
        announce(result)
        return result
    }

    /// A song picked on its own (a search hit, a home card, a shared link): it plays, the user's
    /// queue follows, and AutoPlay carries on from it.
    @discardableResult
    func playSong(_ song: Song, source: QueueSource) -> QueueEditResult {
        let result = queue.playSong(song, source: source)
        announce(result)
        return result
    }

    /// The Shuffle button on an album or playlist page: the list plays shuffled, from a random track.
    @discardableResult
    func shufflePlay(_ songs: [Song], s