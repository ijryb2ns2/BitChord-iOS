import Foundation
import BitChordCore
import PlaybackQueue
import Automix
import Combine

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
    @Published var videoTransitionStatus: VideoTransitionStatus = .idle
    @Published var failedVideoTransitionID: String?
    @Published var videoFailureDismissTask: Task<Void, Never>?
    @Published var musicOnlyWaitingForSwap = false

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
    }

    private func bindEngine() {
        engine.$currentItem
            .receive(on: DispatchQueue.main)
            .sink { [weak self] item in self?.applyCurrentItem(item) }
            .store(in: &cancellables)
        engine.$isPlaying
            .receive(on: DispatchQueue.main)
            .sink { [weak self] playing in self?.isPlaying = playing }
            .store(in: &cancellables)
        engine.$duration
            .receive(on: DispatchQueue.main)
            .sink { [weak self] duration in self?.duration = duration }
            .store(in: &cancellables)
        engine.$error
            .receive(on: DispatchQueue.main)
            .sink { [weak self] error in self?.errorMessage = error?.localizedDescription }
            .store(in: &cancellables)
    }

    private func bindVideo() {
        video.$status
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in self?.videoTransitionStatus = status }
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

    func updatePosition() {
        position = engine.position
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
