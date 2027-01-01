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
    func playback(progress song: Song, positionMs: Int64, durationMs: Int64)
    func playback(didFail song: Song?, message: String)
}

/// The queue's current item as the UI sees it. The engine's `PlayableItem` is the same data plus
/// source metadata; this keeps the SwiftUI layer out of the playback package's internals.
struct CurrentPlayback: Equatable {
    let song: Song
    let position: TimeInterval
    let duration: TimeInterval
    let isPlaying: Bool
    let status: PipelineStatus
    let volume: Double
    let shuffle: Bool
    let repeatMode: RepeatMode
    let queue: [Song]
    let currentIndex: Int?
    let notice: QueueNotice?
    let videoTransitionStatus: VideoTransitionStatus
    let failedVideoTransitionID: String?
    let musicOnlyWaitingForSwap: Bool
    let stats: PlaybackStats?
    let speed: Double
    let currentStream: ResolvedVideoStream?
    let sourceOnDisk: Bool
    let playingFromSource: Bool
}

@MainActor
final class PlayerController: ObservableObject {
    @Published var currentSong: Song?
    @Published var isPlaying = false
    @Published var position: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var volume: Double = 1
    @Published var shuffle = false
    @Published var repeatMode: RepeatMode = .off
    @Published var queue: [Song] = []
    @Published var currentIndex: Int?
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var notice: QueueNotice?
    @Published var videoTransitionStatus: VideoTransitionStatus = .idle
    @Published var failedVideoTransitionID: String?
    @Published var videoFailureDismissTask: Task<Void, Never>?
    @Published var musicOnlyWaitingForSwap = false
    @Published var stats: PlaybackStats?
    @Published var speed: Double = 1
    @Published var currentStream: ResolvedVideoStream?
    @Published var sourceOnDisk = false
    @Published var playingFromSource = false

    let engine: AudioPlayerEngine
    let video: VideoPlaybackCoordinator
    let versionFinder: VersionFinder?
    private let queueStore: QueueStore
    private let historyStore: HistoryStore
    private let settings: AppSettings
    private var cancellables = Set<AnyCancellable>()
    private var positionTask: Task<Void, Never>?
    private var didPlayCurrent = false
    private var isSwappingVersion = false
    private var keepVideoId: String?
    private var pendingVideoSwitch: VideoSwitchRequest?
    private var preheatTask: Task<Void, Never>?
    private var autoMixController: AutoMixController?
    private var observers = [ObjectIdentifier: WeakPlaybackObserver]()
    private var lastReportedPositionMs: Int64 = -1
    private var lastReportAt: Date?
    private var failedAt: (itemID: String, position: TimeInterval)?
    private var awaitingFirstCheckpoint: String?
    private var lastCheckpointMs: [String: Int64] = [:]
    private var qualityUpgrades: QualityUpgradeController?
    private var didResolveCurrentStream = false

    init(engine: AudioPlayerEngine, video: VideoPlaybackCoordinator, versionFinder: VersionFinder? = nil, queueStore: QueueStore, historyStore: HistoryStore, settings: AppSettings) {
        self.engine = engine
        self.video = video
        self.versionFinder = versionFinder
        self.queueStore = queueStore
        self.historyStore = historyStore
        self.settings = settings
        engine.videoTransitionHandler = self
        bindEngine()
        bindVideo()
        restoreQueue()
        startPositionTimer()
        qualityUpgrades = QualityUpgradeController(engine: engine, settings: settings)
    }

    deinit {
        positionTask?.cancel()
        preheatTask?.cancel()
    }

    private func bindEngine() {
        engine.$currentItem
            .receive(on: DispatchQueue.main)
            .sink { [weak self] item in self?.applyCurrentItem(item) }
            .store(in: &cancellables)
        engine.$isPlaying
            .receive(on: DispatchQueue.main)
            .sink { [weak self] playing in self?.applyPlaying(playing) }
            .store(in: &cancellables)
        engine.$duration
            .receive(on: DispatchQueue.main)
            .sink { [weak self] duration in self?.duration = duration }
            .store(in: &cancellables)
        engine.$error
            .receive(on: DispatchQueue.main)
            .sink { [weak self] error in self?.applyError(error) }
            .store(in: &cancellables)
        engine.$position
            .receive(on: DispatchQueue.main)
            .sink { [weak self] position in self?.position = position }
            .store(in: &cancellables)
        engine.$queue
            .receive(on: DispatchQueue.main)
            .sink { [weak self] songs in self?.queue = songs }
            .store(in: &cancellables)
        engine.$currentIndex
            .receive(on: DispatchQueue.main)
            .sink { [weak self] index in self?.currentIndex = index }
            .store(in: &cancellables)
        engine.$volume
            .receive(on: DispatchQueue.main)
            .sink { [weak self] volume in self?.volume = volume }
            .store(in: &cancellables)
        engine.$shuffle
            .receive(on: DispatchQueue.main)
            .sink { [weak self] shuffle in self?.shuffle = shuffle }
            .store(in: &cancellables)
        engine.$repeatMode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] mode in self?.repeatMode = mode }
            .store(in: &cancellables)
        engine.$speed
            .receive(on: DispatchQueue.main)
            .sink { [weak self] speed in self?.speed = speed }
            .store(in: &cancellables)
        engine.$stats
            .receive(on: DispatchQueue.main)
            .sink { [weak self] stats in self?.stats = stats }
            .store(in: &cancellables)
        engine.$currentStream
            .receive(on: DispatchQueue.main)
            .sink { [weak self] stream in self?.currentStream = stream }
            .store(in: &cancellables)
        engine.$sourceOnDisk
            .receive(on: DispatchQueue.main)
            .sink { [weak self] onDisk in self?.sourceOnDisk = onDisk }
            .store(in: &cancellables)
        engine.$playingFromSource
            .receive(on: DispatchQueue.main)
            .sink { [weak self] fromSource in self?.playingFromSource = fromSource }
            .store(in: &cancellables)
    }

    private func bindVideo() {
        video.$status
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in self?.videoTransitionStatus = status }
            .store(in: &cancellables)
        video.$currentStream
            .receive(on: DispatchQueue.main)
            .sink { [weak self] stream in
                guard let self, stream != nil else { return }
                self.currentStream = stream
            }
            .store(in: &cancellables)
    }

    private func restoreQueue() {
        let restored = queueStore.load()
        queue = restored.songs
        currentIndex = restored.currentIndex
        if let index = restored.currentIndex, queue.indices.contains(index) {
            currentSong = queue[index]
            position = restored.position
            engine.load(queue[index], startingAt: restored.position, playWhenReady: false)
        }
    }

    private func startPositionTimer() {
        positionTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self else { return }
                self.updatePosition()
            }
        }
    }

    func play(_ song: Song, queue: [Song]? = nil) {
        let songs = queue ?? [song]
        guard let index = songs.firstIndex(where: { $0.id == song.id }) else { return }
        self.queue = songs
        currentIndex = index
        currentSong = song
        didPlayCurrent = false
        engine.load(song, startingAt: 0, playWhenReady: true)
        persistQueue(position: 0)
    }

    func playQueue(_ songs: [Song], startingAt index: Int = 0) {
        guard songs.indices.contains(index) else { return }
        queue = songs
        currentIndex = index
        currentSong = songs[index]
        didPlayCurrent = false
        engine.load(songs[index], startingAt: 0, playWhenReady: true)
        persistQueue(position: 0)
    }

    func togglePlay() {
        if engine.isPlaying { engine.pause() } else { engine.play() }
    }

    func pause() { engine.pause() }
    func resume() { engine.play() }

    func seek(to seconds: TimeInterval) {
        engine.seek(to: seconds)
        position = seconds
        persistQueue(position: seconds)
    }

    func next() {
        guard let index = currentIndex else { return }
        let nextIndex = index + 1
        guard queue.indices.contains(nextIndex) else { return }
        playQueue(queue, startingAt: nextIndex)
    }

    func previous() {
        if position > 3 {
            seek(to: 0)
            return
        }
        guard let index = currentIndex, index > 0 else { return }
        playQueue(queue, startingAt: index - 1)
    }

    func playNext(_ song: Song) {
        if let index = currentIndex {
            queue.insert(song, at: index + 1)
        } else {
            queue.append(song)
        }
        persistQueue(position: position)
    }

    func addToQueue(_ song: Song) {
        queue.append(song)
        persistQueue(position: position)
    }

    func remove(at index: Int) {
        guard queue.indices.contains(index) else { return }
        queue.remove(at: index)
        if currentIndex == index {
            currentIndex = nil
            currentSong = nil
            engine.pause()
        } else if let current = currentIndex, index < current {
            currentIndex = current - 1
        }
        persistQueue(position: position)
    }

    func move(from source: IndexSet, to destination: Int) {
        queue.move(fromOffsets: source, toOffset: destination)
        persistQueue(position: position)
    }

    func setShuffle(_ enabled: Bool) {
        shuffle = enabled
        engine.shuffle = enabled
    }

    func cycleRepeatMode() {
        repeatMode = repeatMode.next
        engine.repeatMode = repeatMode
    }

    func setVolume(_ value: Double) {
        volume = value
        engine.volume = value
    }

    func setSpeed(_ value: Double) {
        speed = value
        engine.speed = value
    }

    func updatePosition() {
        position = engine.position
    }

    func registerObserver(_ observer: PlaybackEventObserver) {
        observers[ObjectIdentifier(observer)] = WeakPlaybackObserver(observer)
    }

    func unregisterObserver(_ observer: PlaybackEventObserver) {
        observers.removeValue(forKey: ObjectIdentifier(observer))
    }

    private func applyCurrentItem(_ item: PlayableItem?) {
        guard let item else { return }
        currentSong = item.song
        if let index = queue.firstIndex(where: { $0.id == item.song.id }) {
            currentIndex = index
        }
        if !didPlayCurrent {
            didPlayCurrent = true
            historyStore.record(item.song)
            let previous = engine.previousItem?.song
            let previousListened = engine.previousItem != nil && engine.position > 0
            observers.values.forEach { $0.playback(didStart: item.song, durationMs: Int64(item.duration * 1000), isPlaying: engine.isPlaying, previous: previous, previousListened: previousListened, previousPositionMs: Int64(engine.position * 1000)) }
        }
        syncVideo(for: item.song, position: engine.position, isPlaying: engine.isPlaying)
        persistQueue(position: engine.position)
    }

    private func applyPlaying(_ playing: Bool) {
        isPlaying = playing
        guard let song = currentSong else { return }
        observers.values.forEach { $0.playback(didChangePlaying: playing, song: song, positionMs: Int64(position * 1000), durationMs: Int64(duration * 1000)) }
        if playing {
            syncVideo(for: song, position: position, isPlaying: true)
        }
    }

    private func applyError(_ error: PlaybackError?) {
        errorMessage = error?.message
        guard let error else { return }
        let song = currentSong
        observers.values.forEach { $0.playback(didFail: song, message: error.message) }
        if let itemID = error.itemID {
            failedAt = (itemID, engine.position)
        }
    }

    private func persistQueue(position: TimeInterval) {
        queueStore.save(QueueSnapshot(songs: queue, currentIndex: currentIndex, position: position))
    }

    func switchVersion(automatic: Bool = false) async {
        guard let song = currentSong, versionFinder != nil else { return }
        guard !isSwappingVersion else {
            if automatic { musicOnlyWaitingForSwap = true }
            return
        }
        isSwappingVersion = true
        defer { isSwappingVersion = false }
        let targetVideo = song.isVideo
        guard let resolved = await versionFinder?.resolveVersion(for: song, wantVideo: targetVideo) else { return }
        guard resolved.id != song.id else { return }
        let wasPlaying = engine.isPlaying
        engine.pause()
        currentSong = resolved
        if let index = queue.firstIndex(where: { $0.id == song.id }) {
            queue[index] = resolved
            currentIndex = index
        }
        engine.load(resolved, startingAt: position, playWhenReady: wasPlaying)
        persistQueue(position: position)
        observers.values.forEach { $0.playback(didSwapTo: resolved) }
    }

    func prepareVideoSwitch(to song: Song, position: TimeInterval, isPlaying: Bool) {
        pendingVideoSwitch = VideoSwitchRequest(song: song, position: position, isPlaying: isPlaying)
    }

    func consumeVideoSwitch() -> VideoSwitchRequest? {
        let request = pendingVideoSwitch
        pendingVideoSwitch = nil
        return request
    }

    func videoTransitionAllowed(outgoing: PlayableItem?, incoming: PlayableItem) -> Bool {
        guard incoming.song.isVideo else { return false }
        if let outgoing, outgoing.song.id == incoming.song.id { return false }
        return true
    }

    private func syncVideo(for song: Song, position: TimeInterval, isPlaying: Bool) {
        guard song.isVideo else {
            video.detachCurrent()
            return
        }
        guard video.currentVideoId != song.videoId else {
            video.updateCurrentPosition(position, isPlaying: isPlaying)
            return
        }
        video.attachCurrent(song: song, position: position, isPlaying: isPlaying)
    }

    func currentPlaybackSnapshot() -> CurrentPlayback {
        CurrentPlayback(
            song: currentSong,
            position: position,
            duration: duration,
            isPlaying: isPlaying,
            status: engine.status,
            volume: volume,
            shuffle: shuffle,
            repeatMode: repeatMode,
            queue: queue,
            currentIndex: currentIndex,
            notice: notice,
            videoTransitionStatus: videoTransitionStatus,
            failedVideoTransitionID: failedVideoTransitionID,
            musicOnlyWaitingForSwap: musicOnlyWaitingForSwap,
            stats: stats,
            speed: speed,
            currentStream: currentStream,
            sourceOnDisk: sourceOnDisk,
            playingFromSource: playingFromSource
        )
    }
}

extension PlayerController: VideoTransitionHandling {
    func videoTransitionDidBegin(outgoing: PlayableItem, incoming: PlayableItem, cue: TimeInterval) {
        guard videoTransitionAllowed(outgoing: outgoing, incoming: incoming) else { return }
        videoFailureDismissTask?.cancel()
        failedVideoTransitionID = nil
        videoTransitionStatus = .preparing
        video.prepareTransition(incoming: incoming, cue: cue, isPlaying: engine.playWhenReady)
    }

    func videoTransitionDidStart(incoming: PlayableItem, cue: TimeInterval) {
        guard videoTransitionAllowed(outgoing: nil, incoming: incoming),
              failedVideoTransitionID != incoming.id else { return }
        videoTransitionStatus = .transitioning(progress: 0)
        video.startTransition(incoming: incoming, cue: cue, isPlaying: engine.playWhenReady)
    }

    func videoTransitionDidProgress(_ progress: Double, incoming: PlayableItem) {
        guard videoTransitionAllowed(outgoing: nil, incoming: incoming),
              failedVideoTransitionID != incoming.id else { return }
        videoTransitionStatus = .transitioning(progress: progress)
        video.updateTransitionProgress(progress)
    }

    func videoTransitionDidFinish(incoming: PlayableItem?) {
        guard let incoming, let song = incoming.song else {
            video.cancelTransition()
            showVideoTransitionFailure()
            return
        }
        videoTransitionStatus = .ready
        video.finishTransition(song: song, position: engine.position, isPlaying: engine.playWhenReady)
    }

    func videoTransitionDidCancel() {
        video.cancelTransition()
        videoFailureDismissTask?.cancel()
        failedVideoTransitionID = nil
        videoTransitionStatus = .idle
    }

    private func showVideoTransitionFailure() {
        videoTransitionStatus = .failed
        failedVideoTransitionID = currentSong?.id
        videoFailureDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.videoTransitionStatus = .idle }
        }
    }
}

private final class WeakPlaybackObserver {
    weak var observer: PlaybackEventObserver?
    init(_ observer: PlaybackEventObserver) { self.observer = observer }
}
