e plays with no tap: this gives it one.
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
    var speed: Fl