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

    var currentSong: Song?
    var currentItem: PlayableItem?
    var queueItems: [PlayableItem] { queue.items }
    var queueSource: QueueSource { queue.source }
    var queueTitle: String? { queue.title }
    var isPlaying = false
    var isBuffering = false
    var position: TimeInterval = 0
    var duration: TimeInterval = 0
    var volume: Float = 1
    var repeatMode: RepeatMode { queue.repeatMode }
    var shuffleEnabled: Bool { queue.shuffleEnabled }
    var pipelineStatus: PipelineStatus = .idle
    var notice: QueueNotice?
    var lyrics: LyricsResult?
    var lyricsLoading = false
    var lyricsError: String?
    var isLyricsVisible = false
    var videoTransitionStatus: VideoTransitionStatus = .idle
    var failedVideoTransitionID: String?
    var currentVideoId: String? { video.currentVideoId }
    var videoPlayer: AVPlayer? { video.player }
    var videoLayer: AVPlayerLayer? { video.layer }
    var incomingVideoId: String? { video.incomingVideoId }
    var incomingVideoLayer: AVPlayerLayer? { video.incomingLayer }
    var videoTransitionProgress: Double { video.transitionProgress }
    var isVideoReady: Bool { video.state == .ready }
    var videoErrorMessage: String? {
        if case .unavailable(let message) = video.state { return message }
        return nil
    }
    var isVersionSwitching = false
    var versionSwitchingSongId: String?
    var isSwappingVersion = false
    var swapProgress: Double = 0
    var versionSwapError: String?
    var isMusicOnly = false
    var isInParty = false
    var controlsLocked = false
    var hasActiveQueue: Bool { !queue.items.isEmpty }
    var canSkipNext: Bool { queue.canSkipNext }
    var canSkipPrevious: Bool { queue.canSkipPrevious }
    var currentIndex: Int? { queue.currentIndex }

    private var engineTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var videoFailureDismissTask: Task<Void, Never>?
    private var versionSwapTask: Task<Void, Never>?
    private var preheatTask: Task<Void, Never>?
    private var lastProgressSave: Date = .distantPast
    private var lastSavedPosition: TimeInterval = 0
    private var didStartCurrent = false
    private var previousSong: Song?
    private var previousListened = false
    private var previousPositionMs: Int64 = 0
    private var currentCheckpoint: PlaybackCheckpoint?
    private var musicOnlyHold: PlayableItem?
    private var musicOnlyWaitingForSwap = false
    private var musicOnlyWaitingForMix = false
    private var holdingTransitionsForSwap = false
    private var pendingVideoTransition: PlayableItem?
    private var pendingVideoTransitionCue: TimeInterval = 0
    private var pendingVideoTransitionPlaying = false
    private var lastVideoTransitionPosition: TimeInterval = 0
    private var videoTransitionRafTask: Task<Void, Never>?
    private var didPreheatCurrentVideo = false

    init(
        engine: AudioPlayerEngine,
        queue: PlaybackQueueController,
        settings: AppSettings,
        sources: PlaybackSourceFactory,
        video: VideoPlaybackCoordinator,
        likeState: LikeState,
        processors: [AudioDSPProcessor] = []
    ) {
        self.engine = engine
        self.queue = queue
        self.settings = settings
        self.sources = sources
        self.video = video
        self.likeState = likeState
        self.processors = processors
        self.volume = settings.volume
        self.isMusicOnly = settings.preferMusicOnly
        video.onIncomingVideoFailed = { [weak self] videoId, error in
            Task { @MainActor in
                self?.handleIncomingVideoFailure(videoId: videoId, error: error)
            }
        }
        engineTask = Task { [weak self] in
            await self?.observeEngine()
        }
        bindQueue()
        restorePersistedQueue()
    }

    deinit {
        engineTask?.cancel()
        lyricsTask?.cancel()
        noticeTask?.cancel()
        videoFailureDismissTask?.cancel()
        versionSwapTask?.cancel()
        preheatTask?.cancel()
        videoTransitionRafTask?.cancel()
    }

    // MARK: - Observers

    func addObserver(_ observer: PlaybackEventObserver) {
        observers[ObjectIdentifier(observer)] = observer
    }

    func removeObserver(_ observer: PlaybackEventObserver) {
        observers.removeValue(forKey: ObjectIdentifier(observer))
    }

    private func notifyObservers(_ block: (PlaybackEventObserver) -> Void) {
        observers.values.forEach(block)
    }

    private func bindQueue() {
        queue.onChange = { [weak self] in
            Task { @MainActor in self?.handleQueueChange() }
        }
        queue.onCurrentChanged = { [weak self] item, previous in
            Task { @MainActor in self?.handleCurrentChanged(item, previous: previous) }
        }
    }

    private func handleQueueChange() {
        notifyObservers { $0.playbackQueueDidChange() }
    }

    private func handleCurrentChanged(_ item: PlayableItem?, previous: PlayableItem?) {
        currentItem = item
        currentSong = item?.song
        didStartCurrent = false
        lyrics = nil
        lyricsError = nil
        lyricsTask?.cancel()
        videoTransitionRafTask?.cancel()
        pendingVideoTransition = nil
        videoTransitionStatus = .idle
        failedVideoTransitionID = nil
        video.cancelTransition()
        musicOnlyHold = nil
        musicOnlyWaitingForSwap = false
        musicOnlyWaitingForMix = false
        holdingTransitionsForSwap = false
        didPreheatCurrentVideo = false
        preheatTask?.cancel()
        if let item, item.song?.isVideo == true, !isMusicOnly {
            video.preheat(videoId: item.song?.videoId ?? "")
            didPreheatCurrentVideo = true
        }
    }

    // MARK: - Queue playback

    func playQueue(
        _ items: [PlayableItem],
        startAt index: Int = 0,
        source: QueueSource = .unknown,
        title: String? = nil
    ) {
        queue.replace(items, startAt: index, source: source, title: title)
        if let item = queue.current {
            load(item: item, autoplay: true)
        }
    }

    func playNow(_ item: PlayableItem, source: QueueSource = .unknown, title: String? = nil) {
        playQueue([item], startAt: 0, source: source, title: title)
    }

    func playSong(_ song: Song, source: QueueSource = .unknown, title: String? = nil) {
        playNow(PlayableItem(song: song), source: source, title: title)
    }

    func resumeCurrent() {
        guard currentItem != nil else { return }
        if engine.state == .idle, let item = currentItem {
            load(item: item, autoplay: true)
            return
        }
        Task { await engine.play() }
    }

    func togglePlayPause() {
        guard currentItem != nil else {
            if let first = queue.items.first {
                load(item: first, autoplay: true)
            }
            return
        }
        if isPlaying {
            pause()
        } else {
            resumeCurrent()
        }
    }

    func play() { resumeCurrent() }

    func pause() {
        Task { await engine.pause() }
    }

    func seek(to seconds: TimeInterval) {
        let clamped = max(0, min(seconds, duration > 0 ? duration : seconds))
        Task { await engine.seek(to: clamped) }
        position = clamped
        syncVideo(for: currentSong, position: clamped, isPlaying: isPlaying)
        saveProgress(force: true)
    }

    func skipForward(_ seconds: TimeInterval = 15) { seek(to: position + seconds) }

    func skipBackward(_ seconds: TimeInterval = 15) {
        if position > 3 { seek(to: 0) } else { seek(to: position - seconds) }
    }

    @discardableResult
    func next() -> Bool {
        queue.next()
    }

    @discardableResult
    func previous() -> Bool {
        queue.previous()
    }

    func jumpTo(index: Int) {
        queue.jumpTo(index: index)
    }

    func jumpTo(item: PlayableItem) {
        queue.jumpTo(item: item)
    }

    func removeFromQueue(_ item: PlayableItem) {
        queue.remove(item)
    }

    func moveQueueItem(from source: Int, to destination: Int) {
        queue.move(from: source, to: destination)
    }

    func clearQueue() {
        queue.clear()
        stopPlayback()
    }

    func toggleShuffle() {
        queue.toggleShuffle()
        settings.shuffleEnabled = queue.shuffleEnabled
        showNotice(queue.shuffleEnabled ? "Shuffle on" : "Shuffle off")
    }

    func cycleRepeatMode() {
        queue.cycleRepeatMode()
        settings.repeatMode = queue.repeatMode
        showNotice(queue.repeatMode.label)
    }

    func setVolume(_ value: Float) {
        volume = max(0, min(1, value))
        engine.setVolume(volume)
        settings.volume = volume
    }

    func toggleLyrics() {
        isLyricsVisible.toggle()
        if isLyricsVisible, lyrics == nil, !lyricsLoading { loadLyrics() }
    }

    func toggleMusicOnly() {
        isMusicOnly.toggle()
        settings.preferMusicOnly = isMusicOnly
        if isMusicOnly {
            video.stop()
            if let current = currentItem, current.song?.isVideo == true {
                musicOnlyHold = current
                musicOnlyWaitingForSwap = false
                musicOnlyWaitingForMix = false
                pendingVideoTransition = nil
                video.cancelTransition()
                videoTransitionStatus = .idle
            }
        } else if let held = musicOnlyHold {
            musicOnlyHold = nil
            if held.id == currentItem?.id {
                syncVideo(for: held.song, position: position, isPlaying: isPlaying)
            } else {
                load(item: held, autoplay: isPlaying)
            }
        }
    }

    // MARK: - Internal loading

    private func load(item: PlayableItem, autoplay: Bool) {
        let previous = currentSong
        let previousPosition = Int64(position * 1000)
        let previousListened = previousListened
        currentItem = item
        currentSong = item.song
        didStartCurrent = false
        previousSong = previous
        self.previousListened = previousListened
        previousPositionMs = previousPosition
        currentCheckpoint = nil
        lyrics = nil
        lyricsError = nil
        lyricsTask?.cancel()
        videoTransitionRafTask?.cancel()
        pendingVideoTransition = nil
        pendingVideoTransitionCue = 0
        pendingVideoTransitionPlaying = false
        lastVideoTransitionPosition = position
        videoTransitionStatus = .idle
        failedVideoTransitionID = nil
        video.cancelTransition()
        musicOnlyHold = nil
        musicOnlyWaitingForSwap = false
        musicOnlyWaitingForMix = false
        holdingTransitionsForSwap = false
        didPreheatCurrentVideo = false
        preheatTask?.cancel()
        pipelineStatus = .resolving
        isBuffering = true
        Task { await engine.load(item: item, autoplay: autoplay) }
        if item.song?.isVideo == true, !isMusicOnly {
            video.preheat(videoId: item.song?.videoId ?? "")
            didPreheatCurrentVideo = true
        }
    }

    private func stopPlayback() {
        Task { await engine.stop() }
        currentItem = nil
        currentSong = nil
        position = 0
        duration = 0
        isPlaying = false
        isBuffering = false
        pipelineStatus = .idle
        lyrics = nil
        lyricsError = nil
        video.stop()
        videoTransitionStatus = .idle
        failedVideoTransitionID = nil
        notifyObservers { $0.playbackDidStop() }
    }

    private func observeEngine() async {
        for await event in engine.events {
            await handleEngineEvent(event)
        }
    }

    private func handleEngineEvent(_ event: PlaybackEvent) async {
        switch event {
        case .stateChanged(let state):
            await handleState(state)
        case .positionChanged(let seconds):
            position = seconds
            syncVideoIfNeeded()
        case .durationChanged(let seconds):
            duration = seconds
        case .bufferingChanged(let buffering):
            isBuffering = buffering
            if buffering { pipelineStatus = .buffering } else if isPlaying { pipelineStatus = .playing }
        case .progress(let checkpoint):
            handleCheckpoint(checkpoint)
        case .failed(let message):
            pipelineStatus = .failed(message)
            isBuffering = false
            lyricsLoading = false
            lyricsError = message
        case .ended:
            handleEnded()
        case .queueChanged:
            notifyObservers { $0.playbackQueueDidChange() }
        }
    }

    private func handleState(_ state: PlaybackState) async {
        switch state {
        case .idle:
            isPlaying = false
            isBuffering = false
            pipelineStatus = .idle
        case .resolving:
            pipelineStatus = .resolving
            isBuffering = true
        case .buffering:
            pipelineStatus = .buffering
            isBuffering = true
        case .playing:
            let wasPlaying = isPlaying
            isPlaying = true
            isBuffering = false
            pipelineStatus = .playing
            if !wasPlaying { notifyPlayingChanged() }
            if let song = currentSong { syncVideo(for: song, position: position, isPlaying: true) }
        case .paused:
            isPlaying = false
            isBuffering = false
            pipelineStatus = .paused
            notifyPlayingChanged()
            if let song = currentSong { syncVideo(for: song, position: position, isPlaying: false) }
        case .ended:
            isPlaying = false
            pipelineStatus = .ended
        case .failed(let message):
            pipelineStatus = .failed(message)
            isBuffering = false
        }
    }

    private func handleCheckpoint(_ checkpoint: PlaybackCheckpoint) {
        currentCheckpoint = checkpoint
        position = checkpoint.position
        duration = checkpoint.duration
        isPlaying = checkpoint.isPlaying
        if !didStartCurrent, let song = currentSong {
            didStartCurrent = true
            notifyObservers {
                $0.playback(
                    didStart: song,
                    durationMs: Int64(checkpoint.duration * 1000),
                    isPlaying: checkpoint.isPlaying,
                    previous: previousSong,
                    previousListened: previousListened,
                    previousPositionMs: previousPositionMs
                )
            }
            previousSong = nil
            previousListened = false
            previousPositionMs = 0
            loadLyrics()
            if song.isVideo, !isMusicOnly {
                syncVideo(for: song, position: checkpoint.position, isPlaying: checkpoint.isPlaying)
            }
        }
        notifyObservers {
            $0.playback(
                progress: currentSong ?? checkpoint.song,
                positionMs: Int64(checkpoint.position * 1000),
                durationMs: Int64(checkpoint.duration * 1000),
                isPlaying: checkpoint.isPlaying
            )
        }
        saveProgressIfNeeded(checkpoint: checkpoint)
    }

    private func handleEnded() {
        saveProgress(force: true)
        let advanced = next()
        if !advanced {
            isPlaying = false
            pipelineStatus = .ended
            video.pauseIfNeeded()
        }
    }

    private func notifyPlayingChanged() {
        guard let song = currentSong else { return }
        notifyObservers {
            $0.playback(
                didChangePlaying: isPlaying,
                song: song,
                positionMs: Int64(position * 1000),
                durationMs: Int64(duration * 1000)
            )
        }
    }

    private func syncVideoIfNeeded() {
        guard let song = currentSong else { return }
        syncVideo(for: song, position: position, isPlaying: isPlaying)
    }

    private func syncVideo(for song: Song?, position: TimeInterval, isPlaying: Bool) {
        guard let song, song.isVideo, !isMusicOnly else {
            video.stop()
            return
        }
        video.play(song: song, position: position, isPlaying: isPlaying)
    }

    private func saveProgressIfNeeded(checkpoint: PlaybackCheckpoint) {
        let now = Date()
        guard now.timeIntervalSince(lastProgressSave) >= 5 || abs(checkpoint.position - lastSavedPosition) >= 10 else { return }
        lastProgressSave = now
        lastSavedPosition = checkpoint.position
        saveProgress(force: false)
    }

    private func saveProgress(force: Bool) {
        guard let item = currentItem, let song = item.song else { return }
        let ms = Int64(position * 1000)
        queue.saveCheckpoint(itemID: item.id, positionMs: ms, durationMs: Int64(duration * 1000), isPlaying: isPlaying)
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

    private func restorePersistedQueue() {
        queue.restore()
        if let item = queue.current {
            currentItem = item
            currentSong = item.song
            if let checkpoint = queue.checkpoint(for: item.id) {
                position = checkpoint.positionMs / 1000
                duration = checkpoint.durationMs / 1000
            }
        }
    }

    private func showNotice(_ message: String) {
        notice = QueueNotice(message: message)
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    // MARK: - Version swap

    func swapCurrentVersion(to candidate: Song) {
        guard let current = currentItem else {
            versionSwapError = "No current track"
            return
        }
        guard candidate.id != current.song?.id else { return }
        isVersionSwitching = true
        isSwappingVersion = true
        versionSwitchingSongId = current.song?.id
        swapProgress = 0
        versionSwapError = nil
        holdingTransitionsForSwap = true
        versionSwapTask?.cancel()
        versionSwapTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.engine.swapVersion(
                    current: current,
                    candidate: candidate,
                    progress: { value in
                        Task { @MainActor in self.swapProgress = value }
                    }
                )
                guard !Task.isCancelled else { return }
                let swapped = PlayableItem(song: candidate, source: current.source)
                self.queue.replaceCurrent(with: swapped)
                self.currentItem = swapped
                self.currentSong = candidate
                self.notifyObservers { $0.playback(didSwapTo: candidate) }
                self.isVersionSwitching = false
                self.isSwappingVersion = false
                self.versionSwitchingSongId = nil
                self.holdingTransitionsForSwap = false
                if let held = self.musicOnlyHold {
                    self.musicOnlyHold = nil
                    self.load(item: held, autoplay: self.isPlaying)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.versionSwapError = error.localizedDescription
                self.isVersionSwitching = false
                self.isSwappingVersion = false
                self.versionSwitchingSongId = nil
                self.holdingTransitionsForSwap = false
            }
        }
    }

    // MARK: - Video transition

    func prepareVideoTransition(to incoming: PlayableItem, cue: TimeInterval, isPlaying: Bool) {
        guard videoTransitionAllowed(outgoing: currentItem, incoming: incoming) else {
            video.cancelTransition()
            videoTransitionStatus = .idle
            return
        }
        pendingVideoTransition = incoming
        pendingVideoTransitionCue = cue
        pendingVideoTransitionPlaying = isPlaying
        videoTransitionStatus = .preparing
        video.prepareTransition(incoming: incoming, cue: cue, isPlaying: isPlaying)
    }

    func startVideoTransition(to incoming: PlayableItem, cue: TimeInterval, isPlaying: Bool) {
        guard videoTransitionAllowed(outgoing: currentItem, incoming: incoming) else {
            video.cancelTransition()
            videoTransitionStatus = .idle
            return
        }
        pendingVideoTransition = incoming
        pendingVideoTransitionCue = cue
        pendingVideoTransitionPlaying = isPlaying
        videoTransitionStatus = .transitioning
        video.startTransition(incoming: incoming, cue: cue, isPlaying: isPlaying)
        startTransitionProgressLoop()
    }

    func finishVideoTransition(to incoming: PlayableItem) {
        videoTransitionRafTask?.cancel()
        guard let song = incoming.song else {
            video.cancelTransition()
            videoTransitionStatus = .idle
            return
        }
        video.finishTransition(song: song, position: engine.position, isPlaying: engine.playWhenReady)
        videoTransitionStatus = .idle
        pendingVideoTransition = nil
    }

    func cancelVideoTransition() {
        videoTransitionRafTask?.cancel()
        video.cancelTransition()
        videoTransitionStatus = .idle
        pendingVideoTransition = nil
    }

    private func startTransitionProgressLoop() {
        videoTransitionRafTask?.cancel()
        videoTransitionRafTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let current = self.engine.position
                let target = self.pendingVideoTransitionCue
                let denominator = max(0.01, target - self.lastVideoTransitionPosition)
                let progress = min(1, max(0, (current - self.lastVideoTransitionPosition) / denominator))
                self.video.updateTransitionProgress(progress)
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    private func handleIncomingVideoFailure(videoId: String, error: Error?) {
        if let incoming = pendingVideoTransition, incoming.song?.videoId == videoId {
            showVideoTransitionFailure(for: incoming.id)
        } else {
            showVideoTransitionFailure()
        }
        videoTransitionStatus = .failed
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
              !musicOnlyWaitingForSwap,
              !musicOnlyWaitingForMix,
              musicOnlyHold == nil,
              !settings.preferMusicOnly else { return false }
        guard incoming.song?.isVideo == true, incoming.song?.videoId.isEmpty == false else { return false }
        if let outgoing {
            guard outgoing.song?.isVideo == true, outgoing.song?.videoId.isEmpty == false else { return false }
        }
        return true
    }
}
