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
    let currentStream: ResolvedStream?
    let sourceOnDisk: Bool
    let playingFromSource: Bool
}

@MainActor
final class PlayerController {
    @ObservationIgnored let engine: AudioPlayerEngine
    @ObservationIgnored let queue: PlaybackQueueController
    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored let sources: PlaybackSourceFactory
    @ObservationIgnored var video: VideoPlaybackCoordinator
    @ObservationIgnored let likeState: LikeState
    @ObservationIgnored let processors: [AudioDSPProcessor]

    var currentSong: Song? { queue.state.current?.song }
    var currentIndex: Int? { queue.state.currentIndex }
    var queueItems: [Song] { queue.state.songs }
    var isPlaying: Bool { engine.isPlaying }
    var position: TimeInterval { engine.position }
    var duration: TimeInterval { engine.duration }
    var volume: Double { engine.volume }
    var shuffleEnabled: Bool { queue.state.shuffleEnabled }
    var repeatMode: RepeatMode { queue.state.repeatMode }
    var speed: Double { engine.speed }
    var stats: PlaybackStats? { engine.stats }
    var currentStream: ResolvedStream? { heldStreams[engine.currentItem?.id ?? ""] ?? engine.currentStream }
    var sourceOnDisk: Bool { engine.sourceOnDisk }
    var playingFromSource: Bool { engine.playingFromSource }
    var notice: QueueNotice? { queue.notice }
    var videoTransitionStatus: VideoTransitionStatus { video.status }
    var failedVideoTransitionID: String? { video.failedVideoId }
    var musicOnlyWaitingForSwap: Bool { queue.musicOnlyWaitingForSwap }
    var pipelineStatus: PipelineStatus {
        if engine.error != nil { return .failed(engine.error?.message ?? "") }
        if engine.isBuffering { return currentStream == nil && !isLocalItem ? .resolving : .buffering }
        if engine.isPlaying { return .playing }
        if engine.currentItem != nil { return .paused }
        return .idle
    }
    var isBuffering: Bool { engine.isBuffering }
    var isSwappingVersion: Bool { queue.isSwappingVersion }
    var controlsLocked: Bool { queue.controlsLocked }
    var hasNext: Bool { queue.hasNext }
    var hasPrevious: Bool { queue.hasPrevious }
    var isAutoplayEnabled: Bool { queue.isAutoplayEnabled }
    var sections: QueueSections { queue.sections }
    var playingFrom: PlayingFrom? { queue.playingFrom }
    var signalPath: AudioSignalPath { engine.signalPath }
    var isSmartMixInProgress: Bool { queue.isSmartMixInProgress }
    var copyDuration: TimeInterval? { engine.copyDuration }
    var isLocalItem: Bool { engine.currentItem?.song.localUri != nil }

    private var cancellables = Set<AnyCancellable>()
    private var positionTask: Task<Void, Never>?
    private var observers = [ObjectIdentifier: WeakPlaybackObserver]()
    private var heldStreams: [String: ResolvedStream] = [:]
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
            self?.videoTransitionDidFail(videoId: videoId)
        }
        startPositionTimer()
    }

    deinit {
        positionTask?.cancel()
    }

    private func bindSettings() {
        settings.$preferMusicOnly
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.queue.rebuildMusicOnlyQueue() }
            .store(in: &cancellables)
        settings.$crossfadeEnabled
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in self?.engine.crossfade.isEnabled = enabled }
            .store(in: &cancellables)
        settings.$crossfadeSeconds
            .receive(on: DispatchQueue.main)
            .sink { [weak self] seconds in self?.engine.crossfade.duration = seconds }
            .store(in: &cancellables)
    }

    private func bindQueue() {
        queue.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                self.engine.shuffle = state.shuffleEnabled
                self.engine.repeatMode = state.repeatMode
                if let current = state.current?.song, current.id != engine.currentItem?.song.id {
                    self.engine.load(current, startingAt: state.position, playWhenReady: false)
                }
            }
            .store(in: &cancellables)
    }

    private func bindMusicOnlyConversion() {
        queue.musicOnlyConversion = { [weak self] song in
            guard let self, song.isVideo else { return nil }
            return await self.sources.musicOnlyVersion(for: song)
        }
    }

    private func startPositionTimer() {
        positionTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self else { return }
                self.objectWillChange.send()
            }
        }
    }

    func playSong(_ song: Song, source: QueueSource) -> QueueEditResult {
        let result = queue.playSong(song, source: source)
        if result.accepted {
            engine.load(song, startingAt: 0, playWhenReady: true)
        }
        return result
    }

    func play(_ songs: [Song], startAt index: Int = 0, source: QueueSource) -> QueueEditResult {
        let result = queue.play(songs, startAt: index, source: source)
        if result.accepted, let song = songs[safe: index] {
            engine.load(song, startingAt: 0, playWhenReady: true)
        }
        return result
    }

    func shufflePlay(_ songs: [Song], source: QueueSource) -> QueueEditResult {
        let result = queue.shufflePlay(songs, source: source)
        if result.accepted, let song = queue.state.current?.song {
            engine.load(song, startingAt: 0, playWhenReady: true)
        }
        return result
    }

    func queueFromSwipe(_ song: Song) -> QueueEditResult {
        queue.queueFromSwipe(song)
    }

    func addToQueue(_ song: Song) -> QueueEditResult {
        queue.addToQueue(song)
    }

    func remove(at index: Int) {
        queue.remove(at: index)
    }

    func move(from source: IndexSet, to destination: Int) {
        queue.move(from: source, to: destination)
    }

    func jump(to index: Int) {
        queue.jump(to: index)
    }

    func togglePlayPause() {
        if engine.isPlaying { engine.pause() } else { engine.play() }
    }

    func pause() { engine.pause() }
    func resume() { engine.play() }

    func seek(to seconds: TimeInterval) {
        engine.seek(to: seconds)
        queue.updatePosition(seconds)
    }

    func next() {
        queue.next()
    }

    func previous() {
        if engine.position > 3 {
            seek(to: 0)
            return
        }
        queue.previous()
    }

    func toggleShuffle() { queue.toggleShuffle() }
    func cycleRepeatMode() { queue.cycleRepeatMode() }
    func toggleAutoplay() { queue.toggleAutoplay() }
    func setVolume(_ value: Double) { engine.volume = value }
    func setSpeed(_ value: Double) { engine.speed = value }

    func toggleLike(_ song: Song) {
        let current = likeState.status(for: song.videoId)
        likeState.set(current == .like ? .none : .like, for: song.videoId)
    }

    func likeStatus(of song: Song) -> LikeStatus {
        likeState.status(for: song.videoId)
    }

    func registerObserver(_ observer: PlaybackEventObserver) {
        observers[ObjectIdentifier(observer)] = WeakPlaybackObserver(observer)
    }

    func unregisterObserver(_ observer: PlaybackEventObserver) {
        observers.removeValue(forKey: ObjectIdentifier(observer))
    }

    func currentPlaybackSnapshot() -> CurrentPlayback {
        CurrentPlayback(
            song: currentSong ?? Song.empty,
            position: position,
            duration: duration,
            isPlaying: isPlaying,
            status: pipelineStatus,
            volume: volume,
            shuffle: shuffleEnabled,
            repeatMode: repeatMode,
            queue: queueItems,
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

    private func queueDidChangeItem(_ change: QueueItemChange) {
        guard let song = change.song else { return }
        switch change.kind {
        case .started:
            engine.load(song, startingAt: change.position, playWhenReady: change.playWhenReady)
            notifyStart(song, position: change.position, previous: change.previous, previousListened: change.previousListened, previousPosition: change.previousPosition)
        case .swapped:
            engine.load(song, startingAt: engine.position, playWhenReady: engine.isPlaying)
            observers.values.forEach { $0.playback(didSwapTo: song) }
        case .position:
            queue.updatePosition(engine.position)
        }
    }

    private func notifyStart(_ song: Song, position: TimeInterval, previous: Song?, previousListened: Bool, previousPosition: TimeInterval) {
        observers.values.forEach {
            $0.playback(
                didStart: song,
                durationMs: Int64(duration * 1000),
                isPlaying: engine.isPlaying,
                previous: previous,
                previousListened: previousListened,
                previousPositionMs: Int64(previousPosition * 1000)
            )
        }
    }

    private func streamResolved(itemID: String, stream: ResolvedStream) {
        heldStreams[itemID] = stream
        heldStreamOrder.append(itemID)
        while heldStreamOrder.count > Self.heldStreamLimit {
            let old = heldStreamOrder.removeFirst()
            heldStreams.removeValue(forKey: old)
        }
    }

    private func openedFromDisk(itemID: String) {
        heldStreams.removeValue(forKey: itemID)
    }

    private func fellBackToYouTube(_ item: PlayableItem, reason: PlaybackError?) async -> PlayableItem? {
        guard let error = reason, error.isRecoverable else { return nil }
        let song = item.song
        guard let replacement = await sources.recoveredSource(for: song, reason: error) else { return nil }
        let position = engine.position
        failedAt = (item.id, position)
        engine.load(replacement, startingAt: position, playWhenReady: true)
        return replacement
    }

    private func videoTransitionDidFail(videoId: String) {
        observers.values.forEach { $0.playback(didFail: currentSong, message: L10n.videoTransitionFailed) }
    }
}

extension PlayerController: AudioPlayerEngineDelegate {
    func engineDidStartPlaying(_ item: PlayableItem) {
        queue.markPlaying(item.song, position: engine.position)
        syncVideo(for: item.song, position: engine.position, isPlaying: true)
    }

    func engineDidPause(_ item: PlayableItem) {
        queue.updatePosition(engine.position)
        syncVideo(for: item.song, position: engine.position, isPlaying: false)
    }

    func engineDidProgress(_ item: PlayableItem, position: TimeInterval, duration: TimeInterval) {
        queue.updatePosition(position)
        observers.values.forEach { $0.playback(progress: item.song, positionMs: Int64(position * 1000), durationMs: Int64(duration * 1000)) }
    }

    func engineDidFail(_ item: PlayableItem?, error: PlaybackError) {
        observers.values.forEach { $0.playback(didFail: item?.song, message: error.message) }
        if let itemID = item?.id {
            failedAt = (itemID, engine.position)
        }
    }

    func engineDidFinish(_ item: PlayableItem) {
        queue.itemFinished(item.song, position: engine.position)
    }
}

extension PlayerController: VideoTransitionHandling {
    func videoTransitionAllowed(outgoing: PlayableItem?, incoming: PlayableItem) -> Bool {
        guard incoming.song.isVideo else { return false }
        if let outgoing, outgoing.song.id == incoming.song.id { return false }
        return true
    }

    func videoTransitionDidBegin(outgoing: PlayableItem, incoming: PlayableItem, cue: TimeInterval) {
        guard videoTransitionAllowed(outgoing: outgoing, incoming: incoming) else { return }
        video.prepareTransition(incoming: incoming, cue: cue, isPlaying: engine.playWhenReady)
    }

    func videoTransitionDidStart(incoming: PlayableItem, cue: TimeInterval) {
        guard videoTransitionAllowed(outgoing: nil, incoming: incoming) else { return }
        video.startTransition(incoming: incoming, cue: cue, isPlaying: engine.playWhenReady)
    }

    func videoTransitionDidProgress(_ progress: Double, incoming: PlayableItem) {
        video.updateTransitionProgress(progress)
    }

    func videoTransitionDidFinish(incoming: PlayableItem?) {
        guard let incoming, let song = incoming.song else {
            video.cancelTransition()
            return
        }
        video.finishTransition(song: song, position: engine.position, isPlaying: engine.playWhenReady)
    }

    func videoTransitionDidCancel() {
        video.cancelTransition()
    }
}

private final class WeakPlaybackObserver {
    weak var observer: PlaybackEventObserver?
    init(_ observer: PlaybackEventObserver) { self.observer = observer }
}
