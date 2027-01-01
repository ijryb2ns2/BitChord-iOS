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
    /// Every checkpoint while playing (about every 5 s) and on pause/seek. The history store
    /// uses this to remember where a track was, and the widget shows the position.
    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool)
    /// The engine could not resolve or play the current item.
    func playback(didFail song: Song?, message: String)
    /// The queue changed (reorder, remove, clear, shuffle). The widget and the queue sheet
    /// refresh from the controller's snapshot.
    func playbackQueueDidChange()
}

extension PlaybackEventObserver {
    func playback(didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool, previousPositionMs: Int64) {}
    func playback(didSwapTo song: Song) {}
    func playback(didChangePlaying isPlaying: Bool, song: Song, positionMs: Int64, durationMs: Int64) {}
    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool) {}
    func playback(didFail song: Song?, message: String) {}
    func playbackQueueDidChange() {}
}

/// The playback state the UI reads. Owns the queue and the engine, and forwards engine events
/// to observers. This is the iOS counterpart of `PlayerConnection` plus the service glue.
@MainActor
@Observable
final class PlayerController {
    // MARK: - Published state

    var currentSong: Song?
    var currentItem: PlayableItem?
    var queue: [PlayableItem] = []
    var queueSource: QueueSource = .unknown
    var queueTitle: String?
    var isPlaying = false
    var isBuffering = false
    var position: TimeInterval = 0
    var duration: TimeInterval = 0
    var volume: Float = 1
    var repeatMode: RepeatMode = .off
    var shuffleEnabled = false
    var pipelineStatus: PipelineStatus = .idle
    var notice: QueueNotice?
    var lyrics: LyricsResult?
    var lyricsLoading = false
    var lyricsError: String?
    var isLyricsVisible = false
    var videoTransitionStatus: VideoTransitionStatus = .idle
    var failedVideoTransitionID: String?
    var currentVideoId: String? {
        video.currentVideoId
    }
    var videoPlayer: AVPlayer? {
        video.player
    }
    var videoLayer: AVPlayerLayer? {
        video.layer
    }
    var incomingVideoId: String? {
        video.incomingVideoId
    }
    var incomingVideoLayer: AVPlayerLayer? {
        video.incomingLayer
    }
    var videoTransitionProgress: Double {
        video.transitionProgress
    }
    var isVideoReady: Bool {
        video.state == .ready
    }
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
    var hasActiveQueue: Bool { !queue.isEmpty }
    var canSkipNext: Bool {
        queue.count > 1 || repeatMode != .off
    }
    var canSkipPrevious: Bool {
        queue.count > 1
    }
    var currentIndex: Int? {
        guard let currentItem else { return nil }
        return queue.firstIndex { $0.id == currentItem.id }
    }

    // MARK: - Dependencies

    let engine: PlaybackEngine
    let queueStore: PlaybackQueueStore
    let historyStore: PlaybackHistoryStore
    let lyricsRepository: LyricsRepository
    let video: VideoPlaybackCoordinator
    let settings: AppSettings
    private var observers = NSHashTable<PlaybackEventObserver>.weakObjects()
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
    private var suppressQueueEvent = false
    private var pendingQueueStart: (items: [PlayableItem], index: Int, source: QueueSource, title: String?)?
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
        engine: PlaybackEngine,
        queueStore: PlaybackQueueStore,
        historyStore: PlaybackHistoryStore,
        lyricsRepository: LyricsRepository,
        video: VideoPlaybackCoordinator,
        settings: AppSettings
    ) {
        self.engine = engine
        self.queueStore = queueStore
        self.historyStore = historyStore
        self.lyricsRepository = lyricsRepository
        self.video = video
        self.settings = settings
        self.volume = settings.volume
        self.repeatMode = settings.repeatMode
        self.shuffleEnabled = settings.shuffleEnabled
        self.isMusicOnly = settings.preferMusicOnly
        video.onIncomingVideoFailed = { [weak self] videoId, error in
            Task { @MainActor in
                self?.handleIncomingVideoFailure(videoId: videoId, error: error)
            }
        }
        engineTask = Task { [weak self] in
            await self?.observeEngine()
        }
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
        observers.add(observer)
    }

    func removeObserver(_ observer: PlaybackEventObserver) {
        observers.remove(observer)
    }

    private func notifyObservers(_ block: (PlaybackEventObserver) -> Void) {
        observers.allObjects.forEach(block)
    }

    // MARK: - Queue playback

    func playQueue(
        _ items: [PlayableItem],
        startAt index: Int = 0,
        source: QueueSource = .unknown,
        title: String? = nil
    ) {
        guard !items.isEmpty else { return }
        let safeIndex = min(max(index, 0), items.count - 1)
        let shouldResume = currentItem != nil && items.count == queue.count &&
            zip(items, queue).allSatisfy { $0.id == $1.id }
        if shouldResume, let current = currentItem {
            queueSource = source
            queueTitle = title
            persistQueue()
            if let target = items[safeIndex].id == current.id ? current : items[safeIndex] {
                if target.id == current.id {
                    resumeCurrent()
                } else {
                    load(item: target, autoplay: true)
                }
            }
            return
        }
        queue = items
        queueSource = source
        queueTitle = title
        repeatMode = settings.repeatMode
        shuffleEnabled = settings.shuffleEnabled
        persistQueue()
        notifyQueueChanged()
        load(item: items[safeIndex], autoplay: true)
    }

    func playNow(_ item: PlayableItem, source: QueueSource = .unknown, title: String? = nil) {
        playQueue([item], startAt: 0, source: source, title: title)
    }

    func playSong(_ song: Song, source: QueueSource = .unknown, title: String? = nil) {
        playNow(PlayableItem(song: song), source: source, title: title)
    }

    func resumeCurrent() {
        guard currentItem != nil else { return }
        if engine.state == .idle {
            if let item = currentItem {
                load(item: item, autoplay: true)
            }
            return
        }
        engine.play()
    }

    func togglePlayPause() {
        guard currentItem != nil else {
            if let first = queue.first {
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

    func play() {
        resumeCurrent()
    }

    func pause() {
        engine.pause()
    }

    func seek(to seconds: TimeInterval) {
        let clamped = max(0, min(seconds, duration > 0 ? duration : seconds))
        engine.seek(to: clamped)
        position = clamped
        syncVideo(for: currentSong, position: clamped, isPlaying: isPlaying)
        saveProgress(force: true)
    }

    func skipForward(_ seconds: TimeInterval = 15) {
        seek(to: position + seconds)
    }

    func skipBackward(_ seconds: TimeInterval = 15) {
        if position > 3 {
            seek(to: 0)
        } else {
            seek(to: position - seconds)
        }
    }

    func next() -> Bool {
        guard !queue.isEmpty else { return false }
        if shuffleEnabled {
            if let random = queue.indices.filter({ $0 != currentIndex }).randomElement() {
                load(item: queue[random], autoplay: true)
                return true
            }
        }
        guard let index = currentIndex else {
            if let first = queue.first {
                load(item: first, autoplay: true)
                return true
            }
            return false
        }
        if index + 1 < queue.count {
            load(item: queue[index + 1], autoplay: true)
            return true
        }
        if repeatMode == .all || repeatMode == .one {
            load(item: queue[0], autoplay: true)
            return true
        }
        return false
    }

    func previous() -> Bool {
        guard !queue.isEmpty else { return false }
        if position > 3 {
            seek(to: 0)
            return true
        }
        guard let index = currentIndex else {
            if let first = queue.first {
                load(item: first, autoplay: true)
                return true
            }
            return false
        }
        if index > 0 {
            load(item: queue[index - 1], autoplay: true)
            return true
        }
        if repeatMode == .all {
            load(item: queue[queue.count - 1], autoplay: true)
            return true
        }
        seek(to: 0)
        return true
    }

    func jumpTo(index: Int) {
        guard queue.indices.contains(index) else { return }
        load(item: queue[index], autoplay: true)
    }

    func jumpTo(item: PlayableItem) {
        guard queue.contains(item) else { return }
        load(item: item, autoplay: true)
    }

    func removeFromQueue(_ item: PlayableItem) {
        guard let index = queue.firstIndex(of: item) else { return }
        let wasCurrent = item.id == currentItem?.id
        queue.remove(at: index)
        persistQueue()
        notifyQueueChanged()
        if wasCurrent {
            if queue.isEmpty {
                stopPlayback()
            } else {
                let nextIndex = min(index, queue.count - 1)
                load(item: queue[nextIndex], autoplay: isPlaying)
            }
        }
    }

    func moveQueueItem(from source: Int, to destination: Int) {
        guard queue.indices.contains(source), queue.indices.contains(destination) else { return }
        let item = queue.remove(at: source)
        queue.insert(item, at: destination)
        persistQueue()
        notifyQueueChanged()
    }

    func clearQueue() {
        queue.removeAll()
        persistQueue()
        notifyQueueChanged()
        stopPlayback()
    }

    func toggleShuffle() {
        shuffleEnabled.toggle()
        settings.shuffleEnabled = shuffleEnabled
        persistQueue()
        showNotice(shuffleEnabled ? "Shuffle on" : "Shuffle off")
    }

    func cycleRepeatMode() {
        repeatMode = repeatMode.next
        settings.repeatMode = repeatMode
        persistQueue()
        showNotice(repeatMode.label)
    }

    func setVolume(_ value: Float) {
        volume = max(0, min(1, value))
        engine.setVolume(volume)
        settings.volume = volume
    }

    func toggleLyrics() {
        isLyricsVisible.toggle()
        if isLyricsVisible, lyrics == nil, !lyricsLoading {
            loadLyrics()
        }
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
        engine.load(item: item, autoplay: autoplay)
        persistQueue()
        notifyQueueChanged()
        if item.song?.isVideo == true, !isMusicOnly {
            video.preheat(videoId: item.song?.videoId ?? "")
            didPreheatCurrentVideo = true
        }
    }

    private func stopPlayback() {
        engine.stop()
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
        persistQueue()
        notifyQueueChanged()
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
            if buffering {
                pipelineStatus = .buffering
            } else if isPlaying {
                pipelineStatus = .playing
            }
        case .progress(let checkpoint):
            handleCheckpoint(checkpoint)
        case .failed(let message):
            pipelineStatus = .failed(message)
            isBuffering = false
            lyricsLoading = false
            lyricsError = message
            notifyObservers { $0.playback(didFail: currentSong, message: message) }
        case .ended:
            handleEnded()
        case .queueChanged:
            notifyQueueChanged()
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
            if !wasPlaying {
                notifyPlayingChanged()
            }
            if let song = currentSong {
                syncVideo(for: song, position: position, isPlaying: true)
            }
        case .paused:
            isPlaying = false
            isBuffering = false
            pipelineStatus = .paused
            notifyPlayingChanged()
            if let song = currentSong {
                syncVideo(for: song, position: position, isPlaying: false)
            }
        case .ended:
            isPlaying = false
            pipelineStatus = .ended
        case .failed(let message):
            pipelineStatus = .failed(message)
            isBuffering = false
            notifyObservers { $0.playback(didFail: currentSong, message: message) }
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
        historyStore.saveCheckpoint(
            itemID: item.id,
            song: song,
            positionMs: ms,
            durationMs: Int64(duration * 1000),
            isPlaying: isPlaying
        )
    }

    private func loadLyrics() {
        guard let song = currentSong else { return }
        lyricsTask?.cancel()
        lyricsLoading = true
        lyricsError = nil
        lyricsTask = Task { [weak self] in
            do {
                let result = try await self?.lyricsRepository.lyrics(for: song)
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

    private func persistQueue() {
        queueStore.save(
            items: queue,
            currentID: currentItem?.id,
            source: queueSource,
            title: queueTitle,
            repeatMode: repeatMode,
            shuffle: shuffleEnabled
        )
    }

    private func restorePersistedQueue() {
        guard let snapshot = queueStore.load() else { return }
        queue = snapshot.items
        queueSource = snapshot.source
        queueTitle = snapshot.title
        repeatMode = snapshot.repeatMode
        shuffleEnabled = snapshot.shuffle
        if let currentID = snapshot.currentID,
           let item = queue.first(where: { $0.id == currentID }) {
            currentItem = item
            currentSong = item.song
            if let checkpoint = historyStore.checkpoint(for: item.id) {
                position = checkpoint.positionMs / 1000
                duration = checkpoint.durationMs / 1000
            }
        }
    }

    private func notifyQueueChanged() {
        guard !suppressQueueEvent else { return }
        notifyObservers { $0.playbackQueueDidChange() }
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
                if let index = self.queue.firstIndex(where: { $0.id == current.id }) {
                    self.queue[index] = swapped
                }
                self.currentItem = swapped
                self.currentSong = candidate
                self.persistQueue()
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
