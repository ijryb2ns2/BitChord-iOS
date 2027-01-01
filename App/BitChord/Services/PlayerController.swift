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
    func playback(didAdvanceTo song: Song?, previous: Song?, listened: Bool)
    func playback(didFail song: Song?, message: String)
    func playback(didUpdateQueue items: [PlayableItem], currentIndex: Int?)
}

/// The UI's view of the playback engine. Every mutation goes through here so the queue, the
/// engine, the scrobble bookkeeping and the widget stay in sync.
@MainActor
@Observable
final class PlayerController {
    // MARK: - Published state

    var currentItem: PlayableItem?
    var queue: [PlayableItem] = []
    var currentIndex: Int?
    var isPlaying = false
    var isBuffering = false
    var positionMs: Int64 = 0
    var durationMs: Int64 = 0
    var volume: Double = 1.0
    var repeatMode: RepeatMode = .off
    var shuffleEnabled = false
    var pipelineStatus: PipelineStatus = .idle
    var errorMessage: String?
    var notice: QueueNotice?
    var isSeeking = false
    var seekPositionMs: Int64 = 0
    var isLoadingMore = false
    var hasMore = true
    var isPartyMode = false
    var isVideoMode = false
    var videoTransitionStatus: VideoTransitionStatus = .idle
    var failedVideoTransitionID: String?
    var showVideoTransitionFailure = false
    var lyrics: [LyricLine] = []
    var lyricsLoading = false
    var lyricsError: String?
    var activeLyricIndex: Int?
    var isLyricsExpanded = false
    var isQueueExpanded = false
    var isFullScreen = false
    var showControls = true
    var lastControlInteraction = Date()
    var currentTrackArtwork: URL?
    var currentTrackTitle = ""
    var currentTrackArtist = ""
    var currentTrackAlbum = ""
    var currentTrackVideoId: String?
    var currentTrackIsVideo = false
    var currentTrackQuality: String?
    var currentTrackAudioURL: URL?
    var currentTrackVideoURL: URL?
    var currentTrackStreamInfo: StreamInfo?
    var automixEnabled = false
    var automixStyle: AutomixStyle = .balanced
    var automixQueue: [PlayableItem] = []
    var automixTransitionProgress: Double = 0
    var automixIsMixing = false
    var automixBPM: Double?
    var automixWaveform: [Float] = []
    var automixPreviewTracks: [Song] = []
    var karaokeProgress: Double = 0
    var karaokeState: KaraokeState = .idle
    var karaokeModelReady = false
    var karaokeErrorMessage: String?
    var isKaraokeEnabled = false
    var isDownloadingKaraokeModel = false
    var downloadKaraokeProgress: Double = 0
    var isLoadingLyrics = false
    var lyricSource: LyricSource?
    var lyricProvider: LyricProvider?
    var currentLyricOffsetMs: Int64 = 0
    var showLyricTranslation = false
    var translatedLyrics: [LyricLine] = []
    var isTranslatingLyrics = false
    var lyricTranslationError: String?
    var queueHistory: [PlayableItem] = []
    var upcomingQueue: [PlayableItem] = []
    var isUpdatingQueue = false
    var queueVersion = 0
    var playbackGeneration = 0
    var activePlaybackToken = UUID()
    var pendingSeekMs: Int64?
    var pendingPlayState: Bool?
    var lastPositionSaveAt: Date?
    var scrobbleStarted = false
    var scrobbleSubmitted = false
    var didScrobbleCurrent = false
    var playbackStartedAt: Date?
    var accumulatedPlayMs: Int64 = 0
    var lastTickAt: Date?
    var isReplay = false
    var replayHistory: [Song] = []
    var discordPresenceEnabled = false
    var discordStartAt: Date?
    var widgetSnapshot: WidgetPlaybackSnapshot?
    var lastErrorAt: Date?
    var retryCount = 0
    var maxRetries = 3
    var retryTask: Task<Void, Never>?
    var autoRetryEnabled = true
    var networkReachable = true
    var offlineMode = false
    var preloadAhead = 2
    var preloadTask: Task<Void, Never>?
    var videoPreloadTask: Task<Void, Never>?
    var lyricsTask: Task<Void, Never>?
    var automixTask: Task<Void, Never>?
    var karaokeTask: Task<Void, Never>?
    var translationTask: Task<Void, Never>?
    var positionTimer: Timer?
    var controlHideTask: Task<Void, Never>?
    var noticeDismissTask: Task<Void, Never>?
    var errorDismissTask: Task<Void, Never>?
    var observers: [WeakPlaybackEventObserver] = []
    var engine: PlaybackEngine
    var queueManager: PlaybackQueueManager
    var streamResolver: StreamResolver
    var lyricService: LyricService
    var scrobbleService: ScrobbleService
    var automixService: AutomixService
    var karaokeService: KaraokeService
    var settings: AppSettings
    var persistence: PlaybackPersistence
    var analytics: PlaybackAnalytics
    var nowPlayingInfo: NowPlayingInfoManager
    var remoteCommandCenter: RemoteCommandCenter
    var audioSession: AudioSessionManager
    var videoPlayer: VideoPlayerController
    var cache: AudioCache
    var audioDSP: AudioDSP
    var notificationCenter: NotificationCenter
    var userDefaults: UserDefaults
    var mainActor: MainActor
    var logger: Logger

    init(
        engine: PlaybackEngine,
        queueManager: PlaybackQueueManager,
        streamResolver: StreamResolver,
        lyricService: LyricService,
        scrobbleService: ScrobbleService,
        automixService: AutomixService,
        karaokeService: KaraokeService,
        settings: AppSettings,
        persistence: PlaybackPersistence,
        analytics: PlaybackAnalytics,
        nowPlayingInfo: NowPlayingInfoManager,
        remoteCommandCenter: RemoteCommandCenter,
        audioSession: AudioSessionManager,
        videoPlayer: VideoPlayerController,
        cache: AudioCache,
        audioDSP: AudioDSP,
        notificationCenter: NotificationCenter = .default,
        userDefaults: UserDefaults = .standard,
        logger: Logger = .shared
    ) {
        self.engine = engine
        self.queueManager = queueManager
        self.streamResolver = streamResolver
        self.lyricService = lyricService
        self.scrobbleService = scrobbleService
        self.automixService = automixService
        self.karaokeService = karaokeService
        self.settings = settings
        self.persistence = persistence
        self.analytics = analytics
        self.nowPlayingInfo = nowPlayingInfo
        self.remoteCommandCenter = remoteCommandCenter
        self.audioSession = audioSession
        self.videoPlayer = videoPlayer
        self.cache = cache
        self.audioDSP = audioDSP
        self.notificationCenter = notificationCenter
        self.userDefaults = userDefaults
        self.logger = logger
        setupBindings()
        restoreState()
        startPositionTimer()
    }

    deinit {
        positionTimer?.invalidate()
        controlHideTask?.cancel()
        noticeDismissTask?.cancel()
        errorDismissTask?.cancel()
        retryTask?.cancel()
        preloadTask?.cancel()
        videoPreloadTask?.cancel()
        lyricsTask?.cancel()
        automixTask?.cancel()
        karaokeTask?.cancel()
        translationTask?.cancel()
    }

    // MARK: - Setup

    private func setupBindings() {
        engine.onStateChange = { [weak self] state in
            Task { @MainActor in self?.handleEngineState(state) }
        }
        engine.onPositionChange = { [weak self] position, duration in
            Task { @MainActor in self?.handlePosition(position, duration: duration) }
        }
        engine.onError = { [weak self] error in
            Task { @MainActor in self?.handlePlaybackError(error) }
        }
        queueManager.onQueueChange = { [weak self] items, index in
            Task { @MainActor in self?.handleQueueChange(items, index: index) }
        }
        videoPlayer.onStateChange = { [weak self] state in
            Task { @MainActor in self?.handleVideoState(state) }
        }
        remoteCommandCenter.onCommand = { [weak self] command in
            Task { @MainActor in self?.handleRemoteCommand(command) }
        }
        audioSession.onInterruption = { [weak self] interruption in
            Task { @MainActor in self?.handleAudioInterruption(interruption) }
        }
    }

    private func restoreState() {
        guard let snapshot = persistence.loadSnapshot() else { return }
        currentItem = snapshot.currentItem
        queue = snapshot.queue
        currentIndex = snapshot.currentIndex
        positionMs = snapshot.positionMs
        durationMs = snapshot.durationMs
        volume = snapshot.volume
        repeatMode = snapshot.repeatMode
        shuffleEnabled = snapshot.shuffleEnabled
        isVideoMode = snapshot.isVideoMode
        automixEnabled = snapshot.automixEnabled
        automixStyle = snapshot.automixStyle
        isKaraokeEnabled = snapshot.isKaraokeEnabled
        lyrics = snapshot.lyrics
        activeLyricIndex = snapshot.activeLyricIndex
        currentTrackTitle = snapshot.title
        currentTrackArtist = snapshot.artist
        currentTrackAlbum = snapshot.album
        currentTrackVideoId = snapshot.videoId
        currentTrackIsVideo = snapshot.isVideo
        currentTrackArtwork = snapshot.artworkURL
        if snapshot.wasPlaying {
            pendingPlayState = true
        }
    }

    private func startPositionTimer() {
        positionTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickPosition() }
        }
    }

    // MARK: - Queue and playback

    func playQueue(_ items: [PlayableItem], startAt index: Int = 0, autoplay: Bool = true) {
        guard !items.isEmpty else {
            showNotice("Queue is empty")
            return
        }
        queue = items
        currentIndex = max(0, min(index, items.count - 1))
        queueVersion += 1
        queueManager.replace(items, startAt: currentIndex ?? 0)
        if autoplay {
            Task { await loadAndPlayCurrent() }
        } else {
            updateCurrentItem()
        }
        persistSnapshot()
    }

    func playSong(_ song: Song, in items: [Song]? = nil, startAt index: Int = 0) {
        let playable = PlayableItem(song: song)
        let queueItems = (items ?? [song]).map { PlayableItem(song: $0) }
        playQueue(queueItems, startAt: index, autoplay: true)
    }

    func playCurrent() {
        guard currentItem != nil else { return }
        Task { await resumePlayback() }
    }

    func pause() {
        isPlaying = false
        engine.pause()
        videoPlayer.pause()
        savePlaybackProgress()
        updateNowPlaying()
        notifyObservers { $0.playback(didChangePlaying: false, song: currentItem?.song, positionMs: positionMs, durationMs: durationMs) }
    }

    func togglePlay() {
        if isPlaying {
            pause()
        } else {
            playCurrent()
        }
    }

    func skipNext() {
        guard let next = queueManager.nextItem() else {
            if repeatMode == .all || repeatMode == .one {
                seek(to: 0)
                playCurrent()
            } else {
                showNotice("End of queue")
            }
            return
        }
        advance(to: next, listened: true)
    }

    func skipPrevious() {
        if positionMs > 3000 {
            seek(to: 0)
            return
        }
        guard let previous = queueManager.previousItem() else {
            seek(to: 0)
            return
        }
        advance(to: previous, listened: false)
    }

    func advance(to item: PlayableItem, listened: Bool) {
        let previous = currentItem
        currentIndex = queueManager.index(of: item)
        currentItem = item
        queueVersion += 1
        if listened, let song = previous?.song {
            submitScrobbleIfNeeded(song: song, completed: true)
        }
        resetPlaybackState()
        Task { await loadAndPlayCurrent() }
        notifyObservers { $0.playback(didAdvanceTo: item.song, previous: previous?.song, listened: listened) }
    }

    func seek(to ms: Int64) {
        let clamped = max(0, min(ms, durationMs))
        positionMs = clamped
        seekPositionMs = clamped
        isSeeking = true
        pendingSeekMs = clamped
        engine.seek(to: clamped)
        videoPlayer.seek(to: clamped)
        updateLyricIndex()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            self.isSeeking = false
            self.seekPositionMs = self.positionMs
        }
    }

    func setVolume(_ value: Double) {
        volume = max(0, min(1, value))
        engine.setVolume(volume)
        videoPlayer.setVolume(volume)
        userDefaults.set(volume, forKey: "player.volume")
    }

    func toggleShuffle() {
        shuffleEnabled.toggle()
        queueManager.setShuffle(shuffleEnabled)
        showNotice(shuffleEnabled ? "Shuffle on" : "Shuffle off")
        persistSnapshot()
    }

    func cycleRepeatMode() {
        repeatMode = repeatMode.next()
        queueManager.setRepeatMode(repeatMode)
        showNotice("Repeat: \(repeatMode.displayName)")
        persistSnapshot()
    }

    func addToQueue(_ item: PlayableItem) {
        queue.append(item)
        queueManager.append(item)
        showNotice("Added to queue")
        persistSnapshot()
    }

    func removeFromQueue(at index: Int) {
        guard queue.indices.contains(index) else { return }
        let removed = queue.remove(at: index)
        queueManager.remove(at: index)
        if index == currentIndex {
            currentIndex = queue.indices.contains(index) ? index : nil
            currentItem = currentIndex.flatMap { queue[$0] }
        } else if index < (currentIndex ?? -1) {
            currentIndex? -= 1
        }
        queueVersion += 1
        showNotice("Removed \(removed.song.title)")
        persistSnapshot()
    }

    func moveQueueItem(from source: Int, to destination: Int) {
        guard queue.indices.contains(source), queue.indices.contains(destination) else { return }
        let item = queue.remove(at: source)
        queue.insert(item, at: destination)
        queueManager.move(from: source, to: destination)
        if source == currentIndex {
            currentIndex = destination
        } else if source < currentIndex ?? -1, destination >= currentIndex ?? -1 {
            currentIndex? -= 1
        } else if source > currentIndex ?? -1, destination <= currentIndex ?? -1 {
            currentIndex? += 1
        }
        queueVersion += 1
        persistSnapshot()
    }

    func clearQueue() {
        queue.removeAll()
        currentIndex = nil
        currentItem = nil
        queueManager.clear()
        engine.stop()
        videoPlayer.stop()
        resetPlaybackState()
        persistSnapshot()
    }

    // MARK: - Loading

    private func loadAndPlayCurrent() async {
        guard let item = currentItem else { return }
        let generation = playbackGeneration
        playbackGeneration += 1
        activePlaybackToken = UUID()
        pipelineStatus = .resolving
        errorMessage = nil
        isBuffering = true
        updateCurrentItem()
        await loadLyrics(for: item.song)
        do {
            let info = try await streamResolver.resolve(item.song)
            guard generation == playbackGeneration else { return }
            currentTrackStreamInfo = info
            currentTrackAudioURL = info.audioURL
            currentTrackVideoURL = info.videoURL
            currentTrackQuality = info.quality
            if item.song.isVideo, let videoURL = info.videoURL {
                await playVideo(url: videoURL, info: info)
            } else {
                await playAudio(url: info.audioURL, info: info)
            }
        } catch {
            guard generation == playbackGeneration else { return }
            handlePlaybackError(error)
        }
    }

    private func playAudio(url: URL, info: StreamInfo) async {
        do {
            try await audioSession.activate()
            try engine.load(url: url, durationMs: info.durationMs)
            engine.play()
            isPlaying = true
            isBuffering = false
            pipelineStatus = .playing
            startScrobbleTracking()
            updateNowPlaying()
            notifyObservers { $0.playback(didStart: self.currentItem?.song, durationMs: self.durationMs, isPlaying: true, previous: nil, previousListened: false, previousPositionMs: self.positionMs) }
            preloadNext()
        } catch {
            handlePlaybackError(error)
        }
    }

    private func playVideo(url: URL, info: StreamInfo) async {
        isVideoMode = true
        videoPlayer.load(url: url, startPositionMs: positionMs)
        videoPlayer.play()
        isPlaying = true
        isBuffering = false
        pipelineStatus = .playing
        startScrobbleTracking()
        updateNowPlaying()
        notifyObservers { $0.playback(didStart: self.currentItem?.song, durationMs: self.durationMs, isPlaying: true, previous: nil, previousListened: false, previousPositionMs: self.positionMs) }
        preloadNext()
    }

    private func resumePlayback() async {
        guard currentItem != nil else { return }
        if currentTrackAudioURL == nil && currentTrackVideoURL == nil {
            await loadAndPlayCurrent()
            return
        }
        do {
            try await audioSession.activate()
            if currentTrackIsVideo, let url = currentTrackVideoURL {
                videoPlayer.play()
            } else {
                engine.play()
            }
            isPlaying = true
            pipelineStatus = .playing
            startScrobbleTracking()
            updateNowPlaying()
        } catch {
            handlePlaybackError(error)
        }
    }

    private func resetPlaybackState() {
        positionMs = 0
        seekPositionMs = 0
        durationMs = currentItem?.song.durationMs ?? 0
        isBuffering = false
        isSeeking = false
        lyrics = []
        translatedLyrics = []
        activeLyricIndex = nil
        lyricSource = nil
        currentLyricOffsetMs = 0
        scrobbleStarted = false
        scrobbleSubmitted = false
        didScrobbleCurrent = false
        accumulatedPlayMs = 0
        playbackStartedAt = nil
        lastTickAt = nil
        retryCount = 0
        pendingSeekMs = nil
        pendingPlayState = nil
        videoTransitionStatus = .idle
        failedVideoTransitionID = nil
        showVideoTransitionFailure = false
        currentTrackAudioURL = nil
        currentTrackVideoURL = nil
        currentTrackStreamInfo = nil
        currentTrackQuality = nil
        videoPlayer.stop()
        engine.stop()
    }

    private func updateCurrentItem() {
        guard let item = currentItem else {
            currentTrackTitle = ""
            currentTrackArtist = ""
            currentTrackAlbum = ""
            currentTrackVideoId = nil
            currentTrackIsVideo = false
            currentTrackArtwork = nil
            return
        }
        currentTrackTitle = item.song.title
        currentTrackArtist = item.song.artist
        currentTrackAlbum = item.song.album ?? ""
        currentTrackVideoId = item.song.videoId
        currentTrackIsVideo = item.song.isVideo
        currentTrackArtwork = item.song.artworkURL
        durationMs = item.song.durationMs
    }

    // MARK: - Position and lyrics

    private func tickPosition() {
        guard isPlaying else { return }
        let now = Date()
        if let last = lastTickAt {
            accumulatedPlayMs += Int64(now.timeIntervalSince(last) * 1000)
        }
        lastTickAt = now
        if accumulatedPlayMs > 30_000 {
            savePlaybackProgress()
            accumulatedPlayMs = 0
        }
        updateLyricIndex()
    }

    private func handlePosition(_ position: Int64, duration: Int64) {
        guard !isSeeking else { return }
        positionMs = position
        if duration > 0 {
            durationMs = duration
        }
        updateLyricIndex()
        updateNowPlaying()
    }

    private func updateLyricIndex() {
        guard !lyrics.isEmpty else {
            activeLyricIndex = nil
            return
        }
        let adjusted = max(0, positionMs + currentLyricOffsetMs)
        var index: Int?
        for (i, line) in lyrics.enumerated() where line.startMs <= adjusted {
            index = i
        }
        if index != activeLyricIndex {
            activeLyricIndex = index
        }
    }

    func loadLyrics(for song: Song) async {
        lyricsTask?.cancel()
        lyricsLoading = true
        lyricsError = nil
        let token = activePlaybackToken
        lyricsTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await lyricService.fetchLyrics(for: song)
                guard !Task.isCancelled, token == self.activePlaybackToken else { return }
                self.lyrics = result.lines
                self.lyricSource = result.source
                self.currentLyricOffsetMs = result.offsetMs
                self.translatedLyrics = []
                self.activeLyricIndex = nil
                self.updateLyricIndex()
            } catch {
                guard !Task.isCancelled, token == self.activePlaybackToken else { return }
                self.lyrics = []
                self.lyricsError = error.localizedDescription
            }
            self.lyricsLoading = false
        }
    }

    func toggleLyricsExpanded() {
        isLyricsExpanded.toggle()
        if isLyricsExpanded {
            showControlsTemporarily()
        }
    }

    func toggleQueueExpanded() {
        isQueueExpanded.toggle()
    }

    func toggleFullScreen() {
        isFullScreen.toggle()
        showControlsTemporarily()
    }

    func showControlsTemporarily() {
        showControls = true
        lastControlInteraction = Date()
        controlHideTask?.cancel()
        controlHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            if self?.isPlaying == true {
                self?.showControls = false
            }
        }
    }

    func translateCurrentLyrics() async {
        guard !lyrics.isEmpty, !isTranslatingLyrics else { return }
        isTranslatingLyrics = true
        lyricTranslationError = nil
        translationTask?.cancel()
        translationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let translated = try await lyricService.translate(lyrics, target: .zhHant)
                guard !Task.isCancelled else { return }
                self.translatedLyrics = translated
                self.showLyricTranslation = true
            } catch {
                guard !Task.isCancelled else { return }
                self.lyricTranslationError = error.localizedDescription
            }
            self.isTranslatingLyrics = false
        }
    }

    func toggleTranslation() {
        showLyricTranslation.toggle()
    }

    // MARK: - Scrobbling and persistence

    private func startScrobbleTracking() {
        guard let song = currentItem?.song, !scrobbleStarted else { return }
        scrobbleStarted = true
        playbackStartedAt = Date()
        accumulatedPlayMs = 0
        lastTickAt = Date()
        scrobbleService.begin(song: song)
    }

    private func submitScrobbleIfNeeded(song: Song, completed: Bool) {
        guard scrobbleStarted, !scrobbleSubmitted else { return }
        let playedMs = accumulatedPlayMs + (lastTickAt.map { Int64(Date().timeIntervalSince($0) * 1000) } ?? 0)
        let threshold = min(durationMs * 3 / 4, 240_000)
        guard completed || playedMs >= threshold else { return }
        scrobbleSubmitted = true
        Task {
            do {
                try await scrobbleService.scrobble(song: song, positionMs: positionMs, durationMs: durationMs)
                didScrobbleCurrent = true
            } catch {
                logger.error("Scrobble failed: \(error)")
            }
        }
    }

    private func savePlaybackProgress() {
        guard let item = currentItem else { return }
        persistence.saveProgress(item: item, positionMs: positionMs, durationMs: durationMs)
        lastPositionSaveAt = Date()
    }

    func persistSnapshot() {
        persistence.saveSnapshot(PlaybackSnapshot(
            currentItem: currentItem,
            queue: queue,
            currentIndex: currentIndex,
            positionMs: positionMs,
            durationMs: durationMs,
            volume: volume,
            repeatMode: repeatMode,
            shuffleEnabled: shuffleEnabled,
            isVideoMode: isVideoMode,
            automixEnabled: automixEnabled,
            automixStyle: automixStyle,
            isKaraokeEnabled: isKaraokeEnabled,
            lyrics: lyrics,
            activeLyricIndex: activeLyricIndex,
            title: currentTrackTitle,
            artist: currentTrackArtist,
            album: currentTrackAlbum,
            videoId: currentTrackVideoId,
            isVideo: currentTrackIsVideo,
            artworkURL: currentTrackArtwork,
            wasPlaying: isPlaying
        ))
    }

    // MARK: - Automix

    func toggleAutomix() {
        automixEnabled.toggle()
        if automixEnabled {
            Task { await startAutomix() }
        } else {
            automixTask?.cancel()
            automixIsMixing = false
        }
        persistSnapshot()
    }

    func setAutomixStyle(_ style: AutomixStyle) {
        automixStyle = style
        if automixEnabled {
            Task { await restartAutomix() }
        }
        persistSnapshot()
    }

    private func startAutomix() async {
        guard let current = currentItem?.song else {
            showNotice("Start a track before Automix")
            automixEnabled = false
            return
        }
        automixIsMixing = true
        automixTask?.cancel()
        automixTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await automixService.generateNext(
                    current: current,
                    style: self.automixStyle,
                    queue: self.queue.map(\.song),
                    bpm: self.automixBPM,
                    waveform: self.automixWaveform
                )
                guard !Task.isCancelled else { return }
                self.automixQueue = result.tracks.map { PlayableItem(song: $0) }
                self.automixBPM = result.bpm
                self.automixWaveform = result.waveform
                self.automixPreviewTracks = result.previewTracks
                self.automixTransitionProgress = 0
            } catch {
                guard !Task.isCancelled else { return }
                self.automixEnabled = false
                self.automixIsMixing = false
                self.showNotice("Automix failed: \(error.localizedDescription)")
            }
        }
    }

    private func restartAutomix() async {
        automixTask?.cancel()
        await startAutomix()
    }

    func prepareAutomixTransition() async {
        guard automixEnabled, let next = automixQueue.first else { return }
        automixTransitionProgress = 0
        for step in 0..<100 {
            try? await Task.sleep(for: .milliseconds(40))
            automixTransitionProgress = Double(step) / 100
        }
        automixQueue.removeFirst()
        await advance(to: next, listened: true)
        Task { await startAutomix() }
    }

    // MARK: - Karaoke

    func toggleKaraoke() {
        isKaraokeEnabled.toggle()
        if isKaraokeEnabled {
            Task { await enableKaraoke() }
        } else {
            karaokeService.disable()
            karaokeState = .idle
        }
        persistSnapshot()
    }

    private func enableKaraoke() async {
        guard let song = currentItem?.song else {
            isKaraokeEnabled = false
            return
        }
        karaokeState = .preparing
        karaokeErrorMessage = nil
        do {
            if !karaokeModelReady {
                try await downloadKaraokeModel()
            }
            let separated = try await karaokeService.separate(song: song)
            karaokeState = .ready
            karaokeProgress = 1
            audioDSP.setKaraokeStem(separated.instrumentalURL)
            showNotice("Karaoke ready")
        } catch {
            karaokeState = .failed
            karaokeErrorMessage = error.localizedDescription
            isKaraokeEnabled = false
        }
    }

    func downloadKaraokeModel() async throws {
        guard !isDownloadingKaraokeModel else { return }
        isDownloadingKaraokeModel = true
        downloadKaraokeProgress = 0
        defer { isDownloadingKaraokeModel = false }
        do {
            try await karaokeService.downloadModel { progress in
                Task { @MainActor in self.downloadKaraokeProgress = progress }
            }
            karaokeModelReady = true
        } catch {
            karaokeErrorMessage = error.localizedDescription
            throw error
        }
    }

    func retryKaraoke() async {
        isKaraokeEnabled = true
        await enableKaraoke()
    }

    // MARK: - Errors, retry and network

    private func handleEngineState(_ state: PlaybackEngineState) {
        switch state {
        case .idle:
            isPlaying = false
            pipelineStatus = .idle
        case .loading:
            isBuffering = true
            pipelineStatus = .buffering
        case .playing:
            isPlaying = true
            isBuffering = false
            pipelineStatus = .playing
        case .paused:
            isPlaying = false
            pipelineStatus = .paused
        case .ended:
            isPlaying = false
            pipelineStatus = .ended
            handlePlaybackEnded()
        case .failed(let message):
            handlePlaybackError(PlaybackError.engine(message))
        }
    }

    private func handleVideoState(_ state: VideoPlayerState) {
        switch state {
        case .idle:
            isPlaying = false
        case .loading:
            isBuffering = true
        case .playing:
            isPlaying = true
            isBuffering = false
            pipelineStatus = .playing
        case .paused:
            isPlaying = false
            pipelineStatus = .paused
        case .ended:
            handlePlaybackEnded()
        case .failed(let message):
            handlePlaybackError(PlaybackError.video(message))
        }
    }

    private func handlePlaybackEnded() {
        if repeatMode == .one {
            seek(to: 0)
            playCurrent()
            return
        }
        if let next = queueManager.nextItem() {
            advance(to: next, listened: true)
        } else if repeatMode == .all {
            queueManager.resetToFirst()
            if let first = queue.first {
                advance(to: first, listened: true)
            }
        } else {
            isPlaying = false
            pipelineStatus = .ended
            submitScrobbleIfNeeded(song: currentItem?.song, completed: true)
        }
    }

    private func handlePlaybackError(_ error: Error) {
        errorMessage = error.localizedDescription
        pipelineStatus = .failed(error.localizedDescription)
        isBuffering = false
        isPlaying = false
        lastErrorAt = Date()
        analytics.trackPlaybackError(error)
        notifyObservers { $0.playback(didFail: self.currentItem?.song, message: error.localizedDescription) }
        guard autoRetryEnabled, retryCount < maxRetries, networkReachable else {
            showError(error.localizedDescription)
            return
        }
        retryCount += 1
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Double(self?.retryCount ?? 1) * 2))
            guard !Task.isCancelled else { return }
            await self?.loadAndPlayCurrent()
        }
    }

    func retryCurrent() async {
        retryCount = 0
        errorMessage = nil
        await loadAndPlayCurrent()
    }

    func setNetworkReachable(_ reachable: Bool) {
        networkReachable = reachable
        offlineMode = !reachable
        if reachable, errorMessage != nil {
            Task { await retryCurrent() }
        }
    }

    // MARK: - Remote commands and now playing

    private func handleRemoteCommand(_ command: RemoteCommand) {
        switch command {
        case .play:
            playCurrent()
        case .pause:
            pause()
        case .togglePlay:
            togglePlay()
        case .next:
            skipNext()
        case .previous:
            skipPrevious()
        case .seek(let ms):
            seek(to: ms)
        case .changeRepeatMode:
            cycleRepeatMode()
        case .toggleShuffle:
            toggleShuffle()
        }
    }

    private func updateNowPlaying() {
        nowPlayingInfo.update(
            title: currentTrackTitle,
            artist: currentTrackArtist,
            album: currentTrackAlbum,
            artworkURL: currentTrackArtwork,
            durationMs: durationMs,
            positionMs: positionMs,
            isPlaying: isPlaying
        )
        widgetSnapshot = WidgetPlaybackSnapshot(
            title: currentTrackTitle,
            artist: currentTrackArtist,
            artworkURL: currentTrackArtwork,
            isPlaying: isPlaying,
            positionMs: positionMs,
            durationMs: durationMs,
            queueCount: queue.count,
            currentIndex: currentIndex
        )
    }

    // MARK: - Preload

    private func preloadNext() {
        preloadTask?.cancel()
        preloadTask = Task { [weak self] in
            guard let self else { return }
            let upcoming = self.queueManager.upcomingItems(limit: self.preloadAhead)
            for item in upcoming {
                guard !Task.isCancelled else { return }
                _ = try? await self.streamResolver.resolve(item.song)
            }
        }
    }

    // MARK: - Observers and notices

    func addObserver(_ observer: PlaybackEventObserver) {
        observers.append(WeakPlaybackEventObserver(observer))
    }

    func removeObserver(_ observer: PlaybackEventObserver) {
        observers.removeAll { $0.value === observer }
    }

    private func notifyObservers(_ block: (PlaybackEventObserver) -> Void) {
        observers.compactMap(\.value).forEach(block)
    }

    func showNotice(_ message: String) {
        notice = QueueNotice(message: message)
        noticeDismissTask?.cancel()
        noticeDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    func showError(_ message: String) {
        errorMessage = message
        errorDismissTask?.cancel()
        errorDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.errorMessage = nil
        }
    }

    func dismissNotice() {
        notice = nil
        noticeDismissTask?.cancel()
    }

    func dismissError() {
        errorMessage = nil
        errorDismissTask?.cancel()
    }

    // MARK: - Video transition

    func beginVideoTransition(to item: PlayableItem) {
        guard videoTransitionAllowed(outgoing: currentItem, incoming: item) else {
            videoTransitionStatus = .notAllowed
            return
        }
        videoTransitionStatus = .preparing
        video.cancelTransition()
        video.beginTransition(to: item, position: positionMs)
    }

    func confirmVideoTransition(to item: PlayableItem) {
        guard videoTransitionAllowed(outgoing: currentItem, incoming: item) else { return }
        currentItem = item
        currentIndex = queueManager.index(of: item)
        video.finishTransition(song: item.song, position: positionMs, isPlaying: isPlaying)
        videoTransitionStatus = .active
        Task { await loadAndPlayCurrent() }
    }

    func cancelVideoTransition() {
        video.cancelTransition()
        videoTransitionStatus = .idle
    }

    func videoTransitionDidFinish() {
        videoTransitionStatus = .idle
    }

    func videoTransitionDidFail() {
        showVideoTransitionFailure = true
        failedVideoTransitionID = currentItem?.id
        videoTransitionStatus = .failed
        videoFailureDismissTask?.cancel()
        videoFailureDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.showVideoTransitionFailure = false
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
