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
    /// Every checkpoint while playing (about every five seconds) and on pause/seek.
    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool)
    /// Playback stopped with nothing current (the queue was cleared).
    func playbackDidStop()
    /// The current track's like status changed.
    func playback(didChangeLike status: LikeStatus, song: Song)
}

extension PlaybackEventObserver {
    func playback(didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool, previousPositionMs: Int64) {}
    func playback(didSwapTo song: Song) {}
    func playback(didChangePlaying isPlaying: Bool, song: Song, positionMs: Int64, durationMs: Int64) {}
    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool) {}
    func playbackDidStop() {}
    func playback(didChangeLike status: LikeStatus, song: Song) {}
}

/// The app's one player API.
///
/// Binds ``PlaybackQueueController`` (what plays, in which order) to ``AudioPlayerEngine`` (how
/// it sounds): a queue change loads the named entry into the engine; the engine asks the queue
/// what follows for its gapless preload and crossfade, and reports when it moved on by itself so
/// the queue follows. Streams are resolved lazily through ``PlaybackSourceFactory`` under the
/// per-network ceiling and served through the audio cache; the DSP chain sits in the engine's tap.
@MainActor
@Observable
final class PlayerController {
    // MARK: Collaborators

    @ObservationIgnored let engine: AudioPlayerEngine
    @ObservationIgnored let queue: PlaybackQueueController
    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored let sources: PlaybackSourceFactory
    @ObservationIgnored let video: VideoPlaybackCoordinator
    @ObservationIgnored let likeState: LikeState
    @ObservationIgnored let processors: [AudioDSPProcessor]
    /// Sends a rating to YouTube Music; nil keeps likes on the device (signed out, tests).
    @ObservationIgnored var rate: (@Sendable (String, LikeStatus) async throws -> Void)?
    /// Finds the song ↔ music video counterpart of a track (InnerTube's resolveAudio/resolveVideo).
    /// Cancellation is propagated so a lookup for a row the listener left stops its network work.
    @ObservationIgnored var versionFinder: (@MainActor (Song) async throws -> Song?)?
    /// Measures the offset between two versions (Automix's VersionAudioAligner), in ms.
    @ObservationIgnored var versionAligner: (@MainActor (Song, Song) async -> Int64?)?
    /// Whether a Listen Together party member put the current track on, for "Played by".
    @ObservationIgnored var playedBy: (@MainActor (Song) -> String?)?
    /// The second look for a better copy of a track that started below what was asked for
    /// (PlaybackPolicy's QualityUpgrade). Nil: no upgrades (tests that don't ask for them).
    @ObservationIgnored var qualityUpgrades: QualityUpgradeController? {
        didSet { qualityUpgrades?.player = self }
    }
    /// Automix's planner, for its analysis readout (``automixPair``).
    @ObservationIgnored weak var automix: AutomixTransitionPlanner?
    /// Listen Together's say over play and pause (``ListenTogetherSession``): true means the party
    /// handled the press (a locked listener's own pause, or a play held for the party's start).
    @ObservationIgnored var partyTransport: (@MainActor (_ playing: Bool) async -> Bool)?
    /// Tells Listen Together the listener moved the playhead, so the party follows.
    @ObservationIgnored var partySeekIntent: (@MainActor () -> Void)?
    @ObservationIgnored private var observers: [ObjectIdentifier: PlaybackEventObserver] = [:]
    @ObservationIgnored private var trackers: [ChangeTracker] = []

    // MARK: Observable state

    /// The resolved stream behind the current track: its source and declared format (stats for
    /// nerds), loudness. Nil until the stream resolves, and for files on the device.
    private(set) var currentStream: ResolvedStream?
    /// The latest queue action's notice, for the toast above the mini player.
    var notice: QueueNotice?
    /// A version swap (song ↔ video, revert, upgrade) is under way.
    private(set) var isSwappingVersion = false
    /// How far the last song ↔ music video switch got lining the two cuts up (fetching,
    /// measuring, aligned with its offset, failed), for stats for nerds. Scoped to its pair: a
    /// view should ignore a status whose ids don't name the playing track.
    var versionAlignment: VersionAlignmentStatus?
    /// In a Listen Together party: transitions stay off (every device must change track at the
    /// same moment) and Automix measures nothing.
    var isInParty = false {
        didSet {
            if isInParty { karaoke?.stop() }
            updateTransitionSuspension()
        }
    }
    /// The active stem-separation session, if one is running.
    var karaoke: KaraokePlayback?
    /// Device/thermal/memory checks for the SCNet model.
    let karaokeSafety = KaraokeSafety()
    /// In-flight model release after a Karaoke session stops.
    var karaokeRelease: Task<Void, Never>?

    /// Set while the queue follows a move the engine already made, so the queue's report of it
    /// isn't loaded into the engine a second time.
    @ObservationIgnored private var followingEngine = false
    @ObservationIgnored private var lastStartedSong: Song?
    /// The row whose other cut a version swap is loading (Android's `swappingMediaId`): when that
    /// row starts, the listen it carries on must not be booked as a new play. Consumed by the next
    /// start, whatever it is, so a swap whose load failed can never swallow the track after it.
    @ObservationIgnored private var swappedRow: (queueEntryId: String?, videoId: String)?
    /// The last checkpointed position of each item, in ms. The engine resets its own `position`
    /// before announcing a track it had to open itself (nothing preloaded, or a skip), so the
    /// track that just ended is read from here.
    @ObservationIgnored private var lastCheckpointMs: [String: Int64] = [:]
    /// The item whose first checkpoint is still to come: the engine takes it before it has moved
    /// its position onto the new item, so on a preloaded advance it carries the track before's end.
    @ObservationIgnored private var awaitingFirstCheckpoint: String?
    @ObservationIgnored private var lastReportedPlaying = false
    @ObservationIgnored private var reopenCount = 0
    @ObservationIgnored private var holdingTransitionsForSwap = false
    /// A video the listener deliberately switched back to from its audio version: the music-only
    /// preference must leave it alone until the playing song changes (Android's `keepVideoId`).
    @ObservationIgnored private var keepVideoId: String?
    /// The last cache read-ahead update this player asked for. Cache updates are chained through
    /// this so a stop's cancellation can never overtake the plan a queue set right after it.
    @ObservationIgnored private var readAheadJob: Task<Void, Never>?
    /// How long after a track starts the partial add-on copies behind it are dropped (Android's
    /// `FOREIGN_CACHE_PURGE_DELAY_MS`): long enough for a crossfade to be done with the outgoing
    /// track, and for a run of skips to come to rest.
    @ObservationIgnored var addonCachePurgeDelay: Duration = .seconds(30)
    @ObservationIgnored private var addonCachePurge: Task<Void, Never>?
    /// Streams that resolved for a queue row *before* it became the current track, keyed by engine
    /// item id. The engine preloads the next item for a gapless or crossfaded advance, so its stream
    /// resolves while the previous song still plays; holding it here lets ``trackStarted(_:reason:)``
    /// apply it the moment the row is reached, exactly as a live resolution would. Bounded to a
    /// handful, and pruned to the rows still queued.
    @ObservationIgnored private var heldStreams: [String: ResolvedStream] = [:]
    /// The order ids were first held in, so the bound drops the oldest first.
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
        engine.crossfade.videoTransitionHandler = self
        self.video.onIncomingVideoFailed = { [weak self] videoId, _ in
            guard let self, self.videoTransitionStatus != .idle else { return }
            let itemID = self.queue.songs.first { $0.videoId == videoId }?.id
            self.showVideoTransitionFailure(for: itemID)
            DebugLog.w("Player", "incoming video failed during Automix transition: \(videoId)")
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
    /// Where Automix's analysis of the playing pair stands (analysing / analysed / failed…) and
    /// what the planner decided, for stats for nerds. Nil until Automix is first asked.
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
    func shufflePlay(_ songs: [Song], source: QueueSource? = nil) -> QueueEditResult {
        guard !songs.isEmpty else { return .ignored }
        queue.enableShuffleForNextQueue()
        return play(songs, startAt: Int.random(in: songs.indices), source: source)
    }

    /// "Start radio": replaces the queue with YouTube Music's radio for `song`.
    @discardableResult
    func startRadio(from song: Song) async -> RadioStartResult {
        let result = await queue.startRadio(from: song)
        switch result {
        case .started(let name): notice = QueueNotice(message: L10n.radioStarted(name), symbol: AppSymbol.radio)
        case .failed: notice = QueueNotice(message: L10n.couldntLoadTracks, symbol: AppSymbol.error)
        case .refusedByHost: notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: nil)
        case .superseded, .unavailable: break
        }
        return result
    }

    // MARK: - Queue edits

    @discardableResult
    func playNext(_ songs: [Song]) -> QueueEditResult {
        let result = songs.count == 1 ? queue.playNext(songs[0]) : queue.queueSongs(songs, next: true)
        announce(result, next: true)
        return result
    }

    @discardableResult
    func addToQueue(_ songs: [Song]) -> QueueEditResult {
        let result = songs.count == 1 ? queue.addToQueue(songs[0]) : queue.queueSongs(songs, next: false)
        announce(result, next: false)
        return result
    }

    /// A swipe on a song row: play next or add to queue, per the swipe setting.
    @discardableResult
    func queueFromSwipe(_ song: Song) -> QueueEditResult {
        let result = queue.queueFromSwipe(song)
        announce(result, next: settings.swipeToPlayNext)
        return result
    }

    @discardableResult
    func jump(to index: Int) -> QueueEditResult { refusalNotice(queue.jump(to: index)) }

    @discardableResult
    func move(from: Int, to: Int) -> QueueEditResult { refusalNotice(queue.moveInQueue(from: from, to: to)) }

    @discardableResult
    func remove(at index: Int) -> QueueEditResult { refusalNotice(queue.removeFromQueue(at: index)) }

    @discardableResult
    func clearQueue() -> QueueEditResult { refusalNotice(queue.clearUserQueue()) }

    // MARK: - Transport

    func togglePlayPause() {
        if engine.playWhenReady { pause() } else { play() }
    }

    func play() {
        guard currentSong != nil else { return }
        if let partyTransport, isInParty {
            Task { @MainActor [weak self] in
                guard await partyTransport(true) == false else { return }
                self?.playNow()
            }
            return
        }
        playNow()
    }

    private func playNow() {
        guard currentSong != nil else { return }
        if engine.currentItem == nil, let song = currentSong {
            // Restored or failed before it ever opened: load it now.
            engine.load(sources.item(for: song), startingAt: 0, playWhenReady: true)
            return
        }
        if engine.hasEnded {
            // Replaying a queue that ran out goes through the queue, or a late AutoPlay batch
            // would start over the replay (PlaybackQueue report, known gaps).
            followingEngine = true
            queue.seek(toItem: queue.state.currentIndex)
            followingEngine = false
            engine.seek(to: 0)
        }
        engine.play()
        if let song = currentSong { syncVideo(for: song, position: engine.position, isPlaying: true) }
    }

    func pause() {
        musicOnlyHold = nil
        if let partyTransport, isInParty {
            // A listener in a locked party pauses their own device only; anyone else's pause is
            // published to the party.
            Task { @MainActor [weak self] in
                guard await partyTransport(false) == false else { return }
                self?.engine.pause()
            }
            return
        }
        engine.pause()
        if let song = currentSong { syncVideo(for: song, position: engine.position, isPlaying: false) }
    }

    /// Next. Returns false when there is nowhere to go or a party host holds the controls.
    @discardableResult
    func next() -> Bool {
        refusalNotice(queue.skipToNext()) == .done
    }

    /// Previous: back a track within the first 10 s, otherwise to the start of this one.
    @discardableResult
    func previous() -> Bool {
        refusalNotice(queue.skipToPrevious(positionMs: Int64(engine.position * 1_000))) == .done
    }

    func seek(to seconds: TimeInterval) {
        guard !controlsLocked else {
            notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: nil)
            return
        }
        engine.seek(to: seconds)
        // Here rather than in the checkpoint handler, which drops zeros: a seek to the start is real. The engine's
        // position is the clamped target.
        if let song = currentSong { lastCheckpointMs[Self.itemID(for: song)] = Int64(engine.position * 1_000) }
        queue.recordPlayhead(positionMs: Int64(seconds * 1_000), isPlaying: engine.isPlaying)
        if isInParty { partySeekIntent?() }
        if let song = currentSong { syncVideo(for: song, position: engine.position, isPlaying: engine.isPlaying) }
    }

    func toggleShuffle() { queue.toggleShuffle() }
    func cycleRepeatMode() { queue.cycleRepeatMode() }
    func setRepeatMode(_ mode: RepeatMode) { queue.setRepeatMode(mode) }
    func toggleAutoplay() { queue.toggleAutoplay() }

    /// Playback speed, 0.5×–2×, pitch kept. Persisted.
    func setSpeed(_ speed: Float) {
        settings.playbackSpeed = min(max(speed, AudioPlayerEngine.speedRange.lowerBound), AudioPlayerEngine.speedRange.upperBound)
    }

    // MARK: - Sleep timer

    func startSleepTimer(minutes: Int) {
        queue.sleepTimer?.cancel()
        engine.startSleepTimer(.minutes(minutes))
    }

    /// "End of this track". The queue's timer is armed too, so a track that ends the queue isn't
    /// followed by an AutoPlay batch arriving late (PlaybackQueue's `trackDidFinish`).
    func startSleepTimerAfterTrack() {
        queue.sleepTimer?.startAfterTrack()
        engine.startSleepTimer(.endOfTrack)
    }

    func cancelSleepTimer() {
        queue.sleepTimer?.cancel()
        engine.cancelSleepTimer()
    }

    // MARK: - Lyrics

    var lyrics: LyricsResult?
    var lyricsLoading = false
    var lyricsError: String?
    private var lyricsVisible = false
    private var lyricsTask: Task<Void, Never>?

    func toggleLyrics() {
        lyricsVisible.toggle()
        if lyricsVisible, lyrics == nil, !lyricsLoading { loadLyrics() }
    }

    private func loadLyrics() {
        guard let song = currentSong else { return }
        lyricsTask?.cancel()
        lyricsLoading = true
        lyricsError = nil
        lyricsTask = Task { [weak self] in
            do {
                let result = try await self?.queue.lyrics(for: song)
                guard !Task.isCancelled else { return }
                self?.lyrics = result
                self?.lyricsLoading = false
            } catch {
                guard !Task.isCancelled else { return }
                self?.lyricsError = error.localizedDescription
                self?.lyricsLoading = false
            }
        }
    }

    // MARK: - Version swap

    private var swappingSongID: String?
    private var swapProgressValue: Double = 0
    private var versionSwapErrorMessage: String?
    private var versionSwapTask: Task<Void, Never>?

    func swapCurrentVersion(to candidate: Song) {
        guard let current = currentItem else {
            versionSwapErrorMessage = L10n.noCurrentTrack
            return
        }
        guard candidate.id != current.song?.id else { return }
        swappingSongID = current.song?.id
        isSwappingVersion = true
        swapProgressValue = 0
        versionSwapErrorMessage = nil
        holdingTransitionsForSwap = true
        versionSwapTask?.cancel()
        versionSwapTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await engine.swapVersion(
                    current: current,
                    candidate: candidate,
                    progress: { value in
                        Task { @MainActor in self.swapProgressValue = value }
                    }
                )
                guard !Task.isCancelled else { return }
                let swapped = PlayableItem(song: candidate, source: current.source)
                queue.replaceCurrent(with: swapped)
                swappedRow = (queueEntryId: swapped.id, videoId: candidate.videoId)
                notifyObservers { $0.playback(didSwapTo: candidate) }
                self.isSwappingVersion = false
                self.swappingSongID = nil
                self.holdingTransitionsForSwap = false
            } catch {
                guard !Task.isCancelled else { return }
                self.versionSwapErrorMessage = error.localizedDescription
                self.isSwappingVersion = false
                self.swappingSongID = nil
                self.holdingTransitionsForSwap = false
            }
        }
    }

    /// Find the other cut of the playing track and switch to it. The lookup is cancelled when the
    /// listener leaves, and the result is ignored once a newer swap or a track change wins.
    func switchVersion() {
        guard let song = currentSong else { return }
        let requestedID = song.id
        Task { [weak self] in
            guard let self else { return }
            guard let candidate = try await versionFinder?(song) else {
                await MainActor.run { self.versionSwapErrorMessage = L10n.noAlternativeVersion }
                return
            }
            guard !Task.isCancelled,
                  self.currentSong?.id == requestedID,
                  candidate.id != requestedID else { return }
            self.swapCurrentVersion(to: candidate)
        }
    }

    // MARK: - Video transitions

    var videoTransitionStatus: VideoAutomixStatus = .idle
    var failedVideoTransitionID: String?
    private var videoFailureDismissTask: Task<Void, Never>?
    private var transitionRafTask: Task<Void, Never>?

    func prepareVideoTransition(to incoming: PlayableItem, cue: TimeInterval, isPlaying: Bool) {
        guard videoTransitionAllowed(outgoing: currentItem, incoming: incoming) else {
            video.cancelTransition()
            videoTransitionStatus = .idle
            return
        }
        videoTransitionStatus = .preparing
        video.prepareTransition(incoming: incoming, cue: cue, isPlaying: isPlaying)
    }

    func startVideoTransition(to incoming: PlayableItem, cue: TimeInterval, isPlaying: Bool) {
        guard videoTransitionAllowed(outgoing: currentItem, incoming: incoming) else {
            video.cancelTransition()
            videoTransitionStatus = .idle
            return
        }
        videoTransitionStatus = .transitioning
        video.startTransition(incoming: incoming, cue: cue, isPlaying: isPlaying)
        startTransitionProgressLoop(cue: cue)
    }

    func finishVideoTransition(to incoming: PlayableItem) {
        transitionRafTask?.cancel()
        guard let song = incoming.song else {
            video.cancelTransition()
            videoTransitionStatus = .idle
            return
        }
        video.finishTransition(song: song, position: engine.position, isPlaying: engine.playWhenReady)
        videoTransitionStatus = .idle
    }

    func cancelVideoTransition() {
        transitionRafTask?.cancel()
        video.cancelTransition()
        videoTransitionStatus = .idle
    }

    private func startTransitionProgressLoop(cue: TimeInterval) {
        transitionRafTask?.cancel()
        transitionRafTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let progress = min(1, max(0, self.engine.position / max(0.01, cue)))
                self.video.updateTransitionProgress(progress)
                try? await Task.sleep(for: .milliseconds(33))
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

    private func videoTransitionAllowed(outgoing: PlayableItem?, incoming: PlayableItem) -> Bool {
        guard !isInParty,
              !isSwappingVersion,
              !holdingTransitionsForSwap,
              !settings.preferMusicOnly else { return false }
        guard incoming.song?.isVideo == true, incoming.song?.videoId.isEmpty == false else { return false }
        if let outgoing {
            guard outgoing.song?.isVideo == true, outgoing.song?.videoId.isEmpty == false else { return false }
        }
        return true
    }

    private func updateTransitionSuspension() {
        if isInParty || holdingTransitionsForSwap || settings.preferMusicOnly {
            cancelVideoTransition()
        }
    }

    // MARK: - Queue wiring

    private func bindQueue() {
        queue.onChange = { [weak self] in
            Task { @MainActor in self?.handleQueueChange() }
        }
    }

    private func handleQueueChange() {
        notifyObservers { $0.playbackQueueDidChange() }
    }

    private func queueDidChangeItem(_ change: QueueCurrentItemChange) {
        let previous = change.previous
        let current = change.current
        if let current, current.id != lastStartedSong?.id {
            lastStartedSong = current.song
            lyrics = nil
            lyricsError = nil
            lyricsTask?.cancel()
            loadLyrics()
            if current.song?.isVideo == true, !settings.preferMusicOnly {
                video.preheat(videoId: current.song?.videoId ?? "")
            }
        }
        if change.reason == .manual {
            video.cancelTransition()
            videoTransitionStatus = .idle
        }
    }

    private func bindSettings() {
        settings.onChange = { [weak self] key in
            Task { @MainActor in
                guard let self else { return }
                switch key {
                case .volume:
                    self.engine.setVolume(self.settings.volume)
                case .shuffleEnabled:
                    self.queue.shuffleEnabled = self.settings.shuffleEnabled
                case .repeatMode:
                    self.queue.repeatMode = self.settings.repeatMode
                case .preferMusicOnly:
                    self.bindMusicOnlyConversion()
                default:
                    break
                }
            }
        }
    }

    private func bindMusicOnlyConversion() {
        if settings.preferMusicOnly {
            video.stop()
        } else if let song = currentSong, song.isVideo, keepVideoId == nil {
            syncVideo(for: song, position: engine.position, isPlaying: engine.isPlaying)
        }
    }

    private func syncVideo(for song: Song?, position: TimeInterval, isPlaying: Bool) {
        guard let song, song.isVideo, !settings.preferMusicOnly else {
            video.stop()
            return
        }
        video.play(song: song, position: position, isPlaying: isPlaying)
    }

    // MARK: - Engine delegate

    private func trackStarted(_ item: PlayableItem, reason: PlaybackStartReason) {
        let song = item.song
        let positionMs = Int64(engine.position * 1000)
        let durationMs = Int64(engine.duration * 1000)
        let previous = queue.previousSong
        let previousPosition = lastCheckpointMs[item.id] ?? 0
        let listened = queue.previousWasListened
        if let swappedRow, swappedRow.queueEntryId == item.id || swappedRow.videoId == song?.videoId {
            self.swappedRow = nil
            notifyObservers { $0.playback(didSwapTo: song ?? Song.empty) }
            return
        }
        if reason == .preload {
            awaitingFirstCheckpoint = item.id
            return
        }
        awaitingFirstCheckpoint = nil
        lastStartedSong = song
        notifyObservers {
            $0.playback(
                didStart: song ?? Song.empty,
                durationMs: durationMs,
                isPlaying: engine.isPlaying,
                previous: previous,
                previousListened: listened,
                previousPositionMs: previousPosition
            )
        }
        if let song, song.isVideo, !settings.preferMusicOnly {
            syncVideo(for: song, position: engine.position, isPlaying: engine.isPlaying)
        }
        loadLyrics()
    }

    private func engineStateChanged(_ state: PlaybackState) {
        switch state {
        case .playing:
            if !lastReportedPlaying {
                lastReportedPlaying = true
                notifyPlayingChanged()
            }
        case .paused, .idle, .ended, .buffering, .resolving, .failed:
            if lastReportedPlaying {
                lastReportedPlaying = false
                notifyPlayingChanged()
            }
        }
    }

    private func notifyPlayingChanged() {
        guard let song = currentSong else { return }
        notifyObservers {
            $0.playback(
                didChangePlaying: engine.isPlaying,
                song: song,
                positionMs: Int64(engine.position * 1000),
                durationMs: Int64(engine.duration * 1000)
            )
        }
    }

    private func checkpoint(_ checkpoint: PlaybackCheckpoint) {
        let itemID = checkpoint.itemID
        lastCheckpointMs[itemID] = Int64(checkpoint.position * 1000)
        if awaitingFirstCheckpoint == itemID {
            awaitingFirstCheckpoint = nil
            trackStarted(PlayableItem(id: itemID, song: currentSong ?? Song.empty), reason: .preload)
        }
        guard let song = currentSong else { return }
        notifyObservers {
            $0.playback(
                progress: song,
                positionMs: Int64(checkpoint.position * 1000),
                durationMs: Int64(checkpoint.duration * 1000),
                isPlaying: checkpoint.isPlaying
            )
        }
        queue.saveCheckpoint(itemID: itemID, positionMs: Int64(checkpoint.position * 1000), durationMs: Int64(checkpoint.duration * 1000), isPlaying: checkpoint.isPlaying)
    }

    private func playbackEnded() {
        queue.markCurrentListened()
        if queue.canSkipNext {
            queue.next()
        } else {
            engine.pause()
        }
    }

    private func playbackFailed(_ message: String) {
        versionSwapErrorMessage = message
        showNotice(message)
    }

    // MARK: - Likes and observers

    func toggleLike() {
        guard let song = currentSong else { return }
        let next = likeState.status(for: song) == .liked ? LikeStatus.neutral : .liked
        likeState.set(next, for: song)
        notifyObservers { $0.playback(didChangeLike: next, song: song) }
        Task { try? await rate?(song.id, next) }
    }

    func toggleDislike() {
        guard let song = currentSong else { return }
        let next = likeState.status(for: song) == .disliked ? LikeStatus.neutral : .disliked
        likeState.set(next, for: song)
        notifyObservers { $0.playback(didChangeLike: next, song: song) }
        Task { try? await rate?(song.id, next) }
    }

    func addObserver(_ observer: PlaybackEventObserver) {
        observers[ObjectIdentifier(observer)] = observer
    }

    func removeObserver(_ observer: PlaybackEventObserver) {
        observers.removeValue(forKey: ObjectIdentifier(observer))
    }

    private func notifyObservers(_ block: (PlaybackEventObserver) -> Void) {
        observers.values.forEach(block)
    }

    private func showNotice(_ message: String) {
        notice = QueueNotice(message: message)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }
}
