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
    /// Every checkpoint while playing (about every five seconds) and on pause/seeking/end.
    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool)
    /// A track could not be resolved or played. The queue may already have moved on.
    func playback(didFail song: Song, message: String)
}

extension PlaybackEventObserver {
    func playback(didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool, previousPositionMs: Int64) {}
    func playback(didSwapTo song: Song) {}
    func playback(didChangePlaying isPlaying: Bool, song: Song, positionMs: Int64, durationMs: Int64) {}
    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool) {}
    func playback(didFail song: Song, message: String) {}
}

/// The app's player facade. It owns the queue-to-engine mapping, the video coordinator, the
/// scrobble/history side effects and the remote commands; the UI reads `currentSong`, `position`,
/// `isPlaying` and `status` from here and calls the transport methods.
@MainActor
@Observable
final class PlayerController {
    var currentSong: Song?
    var position: TimeInterval = 0
    var duration: TimeInterval = 0
    var isPlaying = false
    var status: PipelineStatus = .idle
    var notice: QueueNotice?
    var volume: Double = 1 {
        didSet { engine.volume = Float(volume) }
    }
    var controlsLocked = false
    var karaoke: KaraokePlayback?
    var karaokeSafety = KaraokeSafety()
    var video: VideoPlaybackCoordinator
    var videoAutomixStatus: VideoAutomixStatus?
    var isInParty = false
    var partyHostId: String?
    var currentStream: ResolvedAudioStream?
    var currentSourceId: String?
    var currentSourceLabel: String?
    var playingFrom: PlayingFrom?
    var lastFailedSong: Song?
    var retryCount = 0
    var sleepTimer: SleepTimerController?
    var automix: AutomixController?
    var crossfadeEnabled = true {
        didSet { engine.crossfadeEnabled = crossfadeEnabled }
    }
    var crossfadeDuration: TimeInterval = 8 {
        didSet { engine.crossfadeDuration = crossfadeDuration }
    }

    private let engine: AudioPlayerEngine
    private let queue: PlaybackQueue
    private let settings: AppSettings
    private let sources: SourceRegistry
    private let repository: SongRepository
    private let downloadLibrary: DownloadLibrary
    private let history: PlaybackHistory
    private let scrobbler: ScrobbleController
    private let discord: DiscordPresence?
    private let replay: ReplayController?
    private let watch: WatchPlayback?
    private let widget: WidgetPlayback?
    private let party: ListenTogetherController?
    private var observers = WeakObserverSet<PlaybackEventObserver>()
    private var currentItemID: String?
    private var currentDurationMs: Int64 = 0
    private var lastCheckpointMs: Int64 = 0
    private var lastScrobbleMs: Int64 = 0
    private var didScrobble = false
    private var didReportStart = false
    private var didReportSwap = false
    private var isSeeking = false
    private var pendingSeek: TimeInterval?
    private var enginePositionTimer: Timer?
    private var lastPositionUpdate = Date()
    private var currentVideoId: String?
    private var videoPlayWhenReady = false
    private var videoPosition: TimeInterval = 0
    private var videoTransitioning = false
    private var videoTransitionProgress = 0.0
    private var videoTransitionItem: PlayableItem?
    private var videoTransitionCue: TimeInterval = 0
    private var videoTransitionIsPlaying = false
    private var videoTransitionStart = Date()
    private var videoTransitionTimer: Timer?
    private var automixObserver: NSObjectProtocol?
    private var queueObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?
    private var partyObserver: NSObjectProtocol?
    private var appModel: AppModel?

    init(
        engine: AudioPlayerEngine,
        queue: PlaybackQueue,
        settings: AppSettings,
        sources: SourceRegistry,
        repository: SongRepository,
        downloadLibrary: DownloadLibrary,
        history: PlaybackHistory,
        scrobbler: ScrobbleController,
        discord: DiscordPresence? = nil,
        replay: ReplayController? = nil,
        watch: WatchPlayback? = nil,
        widget: WidgetPlayback? = nil,
        party: ListenTogetherController? = nil,
        video: VideoPlaybackCoordinator? = nil,
        appModel: AppModel? = nil
    ) {
        self.engine = engine
        self.queue = queue
        self.settings = settings
        self.sources = sources
        self.repository = repository
        self.downloadLibrary = downloadLibrary
        self.history = history
        self.scrobbler = scrobbler
        self.discord = discord
        self.replay = replay
        self.watch = watch
        self.widget = widget
        self.party = party
        self.video = video ?? VideoPlaybackCoordinator(resolver: NullVideoStreamResolver())
        self.appModel = appModel
        self.engine.volume = Float(volume)
        self.engine.crossfadeEnabled = crossfadeEnabled
        self.engine.crossfadeDuration = crossfadeDuration
        self.engine.delegate = self
        self.video.onIncomingVideoFailed = { [weak self] videoId, error in
            Task { @MainActor in
                self?.handleIncomingVideoFailure(videoId: videoId, error: error)
            }
        }
        queueObserver = NotificationCenter.default.addObserver(
            forName: .playbackQueueDidChange,
            object: queue,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.applyQueueChange() }
        }
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .appSettingsDidChange,
            object: settings,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.applySettings() }
        }
        partyObserver = NotificationCenter.default.addObserver(
            forName: .listenTogetherStateDidChange,
            object: party,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.applyPartyState() }
        }
        startPositionTimer()
    }

    deinit {
        enginePositionTimer?.invalidate()
        videoTransitionTimer?.invalidate()
        NotificationCenter.default.removeObserver(queueObserver as Any)
        NotificationCenter.default.removeObserver(settingsObserver as Any)
        NotificationCenter.default.removeObserver(partyObserver as Any)
    }

    func addObserver(_ observer: PlaybackEventObserver) {
        observers.add(observer)
    }

    func removeObserver(_ observer: PlaybackEventObserver) {
        observers.remove(observer)
    }

    func bind(appModel: AppModel) {
        self.appModel = appModel
        if let automix = appModel.automix {
            self.automix = automix
            automix.engine = engine
            automix.queue = queue
            automix.delegate = self
            automixObserver = NotificationCenter.default.addObserver(
                forName: .automixStateDidChange,
                object: automix,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.syncAutomixStatus() }
            }
            syncAutomixStatus()
        }
    }

    func applySettings() {
        engine.crossfadeEnabled = crossfadeEnabled
        engine.crossfadeDuration = crossfadeDuration
        if settings.volume != volume {
            volume = settings.volume
        }
        if settings.preferMusicOnly, karaoke != nil {
            karaoke?.stop()
            karaoke = nil
        }
    }

    func applyPartyState() {
        guard let party else { return }
        let wasHost = isInParty && party.isHost
        isInParty = party.isActive
        partyHostId = party.hostId
        if isInParty, !party.isHost, wasHost == false {
            controlsLocked = true
        } else if !isInParty {
            controlsLocked = false
        }
    }

    func play() {
        guard !controlsLocked else {
            notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: "person.wave.2")
            return
        }
        if currentSong == nil, let first = queue.current {
            load(first, playWhenReady: true)
            return
        }
        engine.play()
    }

    func pause() {
        guard !controlsLocked else {
            notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: "person.wave.2")
            return
        }
        engine.pause()
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { play() }
    }

    func seek(to seconds: TimeInterval) {
        guard !controlsLocked else {
            notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: "person.wave.2")
            return
        }
        isSeeking = true
        pendingSeek = seconds
        engine.seek(to: seconds)
        position = seconds
        videoPosition = seconds
        syncVideo(for: currentSong, position: seconds, isPlaying: isPlaying)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            await MainActor.run {
                guard let self else { return }
                self.isSeeking = false
                self.pendingSeek = nil
            }
        }
    }

    func skipForward() {
        guard !controlsLocked else {
            notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: "person.wave.2")
            return
        }
        queue.next()
    }

    func skipBack() {
        guard !controlsLocked else {
            notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: "person.wave.2")
            return
        }
        if engine.position > 3 {
            seek(to: 0)
        } else {
            queue.previous()
        }
    }

    func next() -> Bool {
        guard !controlsLocked else {
            notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: "person.wave.2")
            return false
        }
        return queue.next()
    }

    func previous() -> Bool {
        guard !controlsLocked else {
            notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: "person.wave.2")
            return false
        }
        return queue.previous()
    }

    func playVideo(_ song: Song) {
        queue.play(song)
    }

    func playAudio(_ song: Song) {
        queue.play(song, preferAudio: true)
    }

    func load(_ item: PlayableItem, playWhenReady: Bool, startPosition: TimeInterval = 0) {
        currentSong = item.song
        currentItemID = item.id
        currentDurationMs = item.song.durationMs
        duration = item.song.duration
        position = startPosition
        videoPosition = startPosition
        lastCheckpointMs = Int64(startPosition * 1000)
        lastScrobbleMs = Int64(startPosition * 1000)
        didScrobble = false
        didReportStart = false
        didReportSwap = false
        currentSourceId = item.sourceId
        currentSourceLabel = item.sourceLabel
        playingFrom = item.playingFrom
        currentStream = item.stream
        status = .resolving
        engine.load(item, startingAt: startPosition, playWhenReady: playWhenReady)
        syncVideo(for: item.song, position: startPosition, isPlaying: playWhenReady)
        if playWhenReady {
            reportStartIfNeeded()
        }
    }

    func replayCurrent() {
        seek(to: 0)
        play()
    }

    func toggleLike() {
        guard let song = currentSong else { return }
        repository.toggleLike(song: song)
    }

    func toggleDislike() {
        guard let song = currentSong else { return }
        repository.toggleDislike(song: song)
    }

    func addToQueue(_ song: Song) {
        queue.append(song)
    }

    func addNext(_ song: Song) {
        queue.addNext(song)
    }

    func addToPlaylist(_ playlistId: String, song: Song) {
        repository.addToPlaylist(playlistId: playlistId, song: song)
    }

    func startKaraoke(mix: KaraokeMix) -> Bool {
        guard let song = currentSong, let stream = currentStream else { return false }
        guard settings.karaokeFeature, !settings.preferMusicOnly else {
            notice = QueueNotice(message: L10n.karaokeUnavailable, symbol: "mic.slash")
            return false
        }
        guard !isInParty else {
            notice = QueueNotice(message: L10n.karaokePartyUnavailable, symbol: "mic.slash")
            return false
        }
        if let reason = karaokeSafety.startFailure {
            notice = QueueNotice(message: L10n.tr(reason), symbol: "mic.slash")
            return false
        }
        let playback = KaraokePlayback(
            song: song,
            stream: stream,
            mix: mix,
            engine: engine,
            model: appModel?.karaokeModel
        )
        karaoke = playback
        playback.onProgress = { [weak self] progress, step, elapsed in
            guard let self else { return }
            if !self.karaokeSafety.accepts(window: progress, step: step, elapsed: elapsed, canMeasure: true) {
                self.karaoke?.stop()
                self.karaoke = nil
                self.notice = QueueNotice(message: L10n.karaokeSlow, symbol: "mic.slash")
            }
        }
        playback.onFailure = { [weak self] message in
            self?.karaoke = nil
            self?.notice = QueueNotice(message: message, symbol: "mic.slash")
        }
        Task {
            do {
                try await playback.start()
            } catch {
                await MainActor.run {
                    self.karaoke = nil
                    self.notice = QueueNotice(message: L10n.karaokeFailed, symbol: "mic.slash")
                }
            }
        }
        return true
    }

    func stopKaraoke() {
        karaoke?.stop()
        karaoke = nil
    }

    func setSleepTimer(minutes: Int?) {
        if let minutes {
            sleepTimer = SleepTimerController(minutes: minutes) { [weak self] in
                self?.pause()
            }
        } else {
            sleepTimer = nil
        }
    }

    func handleRemoteCommand(_ command: RemoteCommand) -> RemoteCommandResult {
        guard currentSong != nil else { return .noActionableNowPlayingItem }
        switch command {
        case .nextTrack:
            return next() ? .success : (controlsLocked ? .commandFailed : .noSuchContent)
        case .previousTrack:
            return previous() ? .success : (controlsLocked ? .commandFailed : .noSuchContent)
        case .like:
            toggleLike()
            return .success
        case .dislike:
            toggleDislike()
            return .success
        case .play:
            play()
            return .success
        case .pause:
            pause()
            return .success
        case .togglePlayPause:
            togglePlayPause()
            return .success
        case .changePlaybackPosition(let seconds):
            guard !controlsLocked else { return .commandFailed }
            seek(to: seconds)
            return .success
        case .skipForward(let seconds):
            guard !controlsLocked else { return .commandFailed }
            seek(to: engine.position + seconds)
            return .success
        case .skipBackward(let seconds):
            guard !controlsLocked else { return .commandFailed }
            seek(to: max(engine.position - seconds, 0))
            return .success
        }
    }

    private func applyQueueChange() {
        guard let change = queue.lastChange else { return }
        let item = change.item
        let itemID = item.id
        let engineBase = engine.currentItemID
        let followingEngine = change.reason == .engineAdvanced || change.reason == .engineFailed
        let playWhenReady = change.playWhenReady
        let start = TimeInterval(max(change.startPositionMs, 0)) / 1_000
        if followingEngine, engineBase == itemID {
            if playWhenReady == false { engine.pause() }
            syncVideo(for: item.song, position: start, isPlaying: playWhenReady == true)
            return
        }
        if change.reason == .restartCurrent, engineBase == itemID {
            engine.seek(to: 0)
            if playWhenReady == true { engine.play() }
            syncVideo(for: item.song, position: 0, isPlaying: playWhenReady == true)
            return
        }
        if engineBase != itemID { currentStream = nil }
        let play = change.reason == .restored ? false : playWhenReady
        engine.load(item, startingAt: start, playWhenReady: play)
        syncVideo(for: item.song, position: start, isPlaying: play == true)
    }

    private func startPositionTimer() {
        enginePositionTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickPosition() }
        }
    }

    private func tickPosition() {
        guard !isSeeking else { return }
        let now = Date()
        let delta = now.timeIntervalSince(lastPositionUpdate)
        lastPositionUpdate = now
        let enginePosition = engine.position
        if engine.isPlaying {
            position = enginePosition
            videoPosition = enginePosition
        } else if position == 0 {
            position = enginePosition
        }
        if let song = currentSong, engine.isPlaying {
            let positionMs = Int64(position * 1000)
            if positionMs - lastCheckpointMs >= 5_000 {
                lastCheckpointMs = positionMs
                history.checkpoint(song: song, positionMs: positionMs)
                observers.values.forEach { $0.playback(progress: song, positionMs: positionMs, durationMs: currentDurationMs, isPlaying: true) }
            }
            maybeScrobble(song: song, positionMs: positionMs)
        }
        if videoTransitioning {
            updateVideoTransition(now: now)
        }
    }

    private func maybeScrobble(song: Song, positionMs: Int64) {
        guard !didScrobble, currentDurationMs > 0 else { return }
        let threshold = min(currentDurationMs * 0.5, 4 * 60_000)
        guard positionMs >= threshold else { return }
        didScrobble = true
        scrobbler.scrobble(song: song, durationMs: currentDurationMs)
    }

    private func reportStartIfNeeded() {
        guard let song = currentSong, !didReportStart else { return }
        didReportStart = true
        history.recordStart(song: song, positionMs: Int64(position * 1000))
        observers.values.forEach {
            $0.playback(
                didStart: song,
                durationMs: currentDurationMs,
                isPlaying: isPlaying,
                previous: nil,
                previousListened: false,
                previousPositionMs: 0
            )
        }
    }

    private func reportSwap(to song: Song) {
        guard !didReportSwap else { return }
        didReportSwap = true
        currentSong = song
        currentDurationMs = song.durationMs
        duration = song.duration
        observers.values.forEach { $0.playback(didSwapTo: song) }
    }

    private func syncVideo(for song: Song?, position: TimeInterval, isPlaying: Bool) {
        guard let song else {
            video.stop()
            currentVideoId = nil
            return
        }
        let videoId = song.videoId
        if videoId != currentVideoId {
            currentVideoId = videoId
            videoPosition = position
            videoPlayWhenReady = isPlaying
            if videoId != nil {
                video.play(song: song, position: position, isPlaying: isPlaying)
            } else {
                video.stop()
            }
        } else if videoId != nil {
            videoPosition = position
            videoPlayWhenReady = isPlaying
            video.sync(position: position, isPlaying: isPlaying)
        }
    }

    private func handleIncomingVideoFailure(videoId: String, error: Error?) {
        if videoTransitioning, videoTransitionItem?.song?.videoId == videoId {
            videoTransitioning = false
            videoTransitionTimer?.invalidate()
            videoTransitionTimer = nil
            videoTransitionProgress = 0
            videoTransitionItem = nil
            video.cancelTransition()
            if let song = currentSong {
                syncVideo(for: song, position: videoPosition, isPlaying: isPlaying)
            }
        }
    }

    private func beginVideoTransition(item: PlayableItem, cue: TimeInterval, isPlaying: Bool) {
        guard item.song?.isVideo == true else { return }
        videoTransitioning = true
        videoTransitionItem = item
        videoTransitionCue = cue
        videoTransitionIsPlaying = isPlaying
        videoTransitionProgress = 0
        videoTransitionStart = Date()
        video.prepareTransition(incoming: item, cue: cue, isPlaying: isPlaying)
        videoTransitionTimer?.invalidate()
        videoTransitionTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateVideoTransition(now: Date()) }
        }
    }

    private func updateVideoTransition(now: Date) {
        guard videoTransitioning, let item = videoTransitionItem else { return }
        let elapsed = now.timeIntervalSince(videoTransitionStart)
        let progress = min(1, elapsed / max(0.1, engine.crossfadeDuration))
        videoTransitionProgress = progress
        video.updateTransitionProgress(progress)
        if progress >= 1 {
            finishVideoTransition(item: item)
        }
    }

    private func finishVideoTransition(item: PlayableItem) {
        guard videoTransitioning else { return }
        videoTransitioning = false
        videoTransitionTimer?.invalidate()
        videoTransitionTimer = nil
        let cue = videoTransitionCue
        let isPlaying = videoTransitionIsPlaying
        video.finishTransition(song: item.song, position: cue, isPlaying: isPlaying)
        videoTransitionItem = nil
        videoTransitionProgress = 0
        currentVideoId = item.song.videoId
        videoPosition = cue
        videoPlayWhenReady = isPlaying
    }

    private func syncAutomixStatus() {
        videoAutomixStatus = automix?.videoStatus
    }
}

extension PlayerController: AudioPlayerEngineDelegate {
    func engineDidStart(item: PlayableItem) {
        currentSong = item.song
        currentItemID = item.id
        currentDurationMs = item.song.durationMs
        duration = item.song.duration
        position = engine.position
        videoPosition = position
        status = .playing
        isPlaying = true
        didReportStart = false
        didReportSwap = false
        reportStartIfNeeded()
        syncVideo(for: item.song, position: position, isPlaying: true)
        discord?.update(song: item.song, position: position, duration: duration, isPlaying: true)
        widget?.update(song: item.song, position: position, duration: duration, isPlaying: true)
        watch?.update(song: item.song, position: position, duration: duration, isPlaying: true)
    }

    func engineDidPause() {
        isPlaying = false
        status = .paused
        syncVideo(for: currentSong, position: position, isPlaying: false)
        if let song = currentSong {
            history.checkpoint(song: song, positionMs: Int64(position * 1000))
            observers.values.forEach { $0.playback(didChangePlaying: false, song: song, positionMs: Int64(position * 1000), durationMs: currentDurationMs) }
            discord?.update(song: song, position: position, duration: duration, isPlaying: false)
            widget?.update(song: song, position: position, duration: duration, isPlaying: false)
            watch?.update(song: song, position: position, duration: duration, isPlaying: false)
        }
    }

    func engineDidPlay() {
        isPlaying = true
        status = .playing
        syncVideo(for: currentSong, position: position, isPlaying: true)
        if let song = currentSong {
            observers.values.forEach { $0.playback(didChangePlaying: true, song: song, positionMs: Int64(position * 1000), durationMs: currentDurationMs) }
            discord?.update(song: song, position: position, duration: duration, isPlaying: true)
            widget?.update(song: song, position: position, duration: duration, isPlaying: true)
            watch?.update(song: song, position: position, duration: duration, isPlaying: true)
        }
    }

    func engineDidProgress(position: TimeInterval, duration: TimeInterval) {
        guard !isSeeking else { return }
        self.position = position
        self.duration = duration
        videoPosition = position
    }

    func engineDidFinish(item: PlayableItem) {
        let finishedSong = item.song
        let positionMs = item.song.durationMs
        history.recordFinish(song: finishedSong, positionMs: positionMs)
        observers.values.forEach {
            $0.playback(
                didStart: finishedSong,
                durationMs: currentDurationMs,
                isPlaying: false,
                previous: finishedSong,
                previousListened: true,
                previousPositionMs: positionMs
            )
        }
        if karaoke?.song.id == finishedSong.id {
            karaoke?.stop()
            karaoke = nil
        }
        if queue.advanceAfterFinish() {
            // The queue observer loads the next item.
            return
        }
        isPlaying = false
        status = .ended
        syncVideo(for: finishedSong, position: 0, isPlaying: false)
    }

    func engineDidFail(item: PlayableItem, error: Error) {
        lastFailedSong = item.song
        status = .failed(error.localizedDescription)
        isPlaying = false
        syncVideo(for: item.song, position: position, isPlaying: false)
        observers.values.forEach { $0.playback(didFail: item.song, message: error.localizedDescription) }
        queue.markFailed(item.id)
    }

    func engineDidSwapItem(item: PlayableItem) {
        currentSong = item.song
        currentItemID = item.id
        currentDurationMs = item.song.durationMs
        duration = item.song.duration
        currentSourceId = item.sourceId
        currentSourceLabel = item.sourceLabel
        currentStream = item.stream
        reportSwap(to: item.song)
        syncVideo(for: item.song, position: position, isPlaying: isPlaying)
    }
}

extension PlayerController: VideoTransitionHandling {
    func prepareIncomingVideo(for item: PlayableItem, position: TimeInterval, isPlaying: Bool) {
        beginVideoTransition(item: item, cue: position, isPlaying: isPlaying)
    }

    func startIncomingVideo(for item: PlayableItem, position: TimeInterval, isPlaying: Bool) {
        video.startTransition(incoming: item, cue: position, isPlaying: isPlaying)
    }

    func finishIncomingVideo(for item: PlayableItem, position: TimeInterval, isPlaying: Bool) {
        finishVideoTransition(item: item)
    }

    func cancelIncomingVideo() {
        videoTransitioning = false
        videoTransitionTimer?.invalidate()
        videoTransitionTimer = nil
        videoTransitionProgress = 0
        videoTransitionItem = nil
        video.cancelTransition()
    }
}

extension PlayerController: AutomixDelegate {
    func automixDidRequestNext(item: PlayableItem, cue: TimeInterval, isPlaying: Bool) {
        queue.enqueueAutomixNext(item, cue: cue, isPlaying: isPlaying)
    }

    func automixDidRequestCrossfade(to item: PlayableItem, duration: TimeInterval) {
        engine.startCrossfade(to: item, duration: duration)
    }

    func automixDidUpdateStatus() {
        syncAutomixStatus()
    }
}
