import Foundation
import Combine
import BitChordKit

@MainActor
final class PlayerController: ObservableObject {
    @Published var currentSong: Song?
    @Published var isPlaying = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var volume: Double = 1
    @Published var repeatMode: RepeatMode = .off
    @Published var shuffleEnabled = false
    @Published var isBuffering = false
    @Published var errorMessage: String?
    @Published var queue: [Song] = []
    @Published var currentIndex: Int?
    @Published var lyrics: [LyricLine] = []
    @Published var isLyricsLoading = false
    @Published var videoTransitionStatus: VideoTransitionStatus = .idle
    @Published var videoTransitionProgress: Double = 0
    @Published var videoQuality: VideoQuality = .auto
    @Published var availableVideoQualities: [VideoQuality] = []

    let engine: AudioPlayerEngine
    let video: VideoPlaybackCoordinator
    private let repository: YTMusicRepository
    private let lyricsRepository: LyricsRepository
    private var cancellables = Set<AnyCancellable>()
    private var currentTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var lastQueueSnapshot: QueueSnapshot?

    init(
        engine: AudioPlayerEngine,
        video: VideoPlaybackCoordinator,
        repository: YTMusicRepository,
        lyricsRepository: LyricsRepository
    ) {
        self.engine = engine
        self.video = video
        self.repository = repository
        self.lyricsRepository = lyricsRepository
        bind()
    }

    private func bind() {
        engine.$currentSong
            .receive(on: DispatchQueue.main)
            .assign(to: &$currentSong)
        engine.$isPlaying
            .receive(on: DispatchQueue.main)
            .assign(to: &$isPlaying)
        engine.$currentTime
            .receive(on: DispatchQueue.main)
            .assign(to: &$currentTime)
        engine.$duration
            .receive(on: DispatchQueue.main)
            .assign(to: &$duration)
        engine.$volume
            .receive(on: DispatchQueue.main)
            .assign(to: &$volume)
        engine.$isBuffering
            .receive(on: DispatchQueue.main)
            .assign(to: &$isBuffering)
        engine.$errorMessage
            .receive(on: DispatchQueue.main)
            .assign(to: &$errorMessage)
        engine.$queue
            .receive(on: DispatchQueue.main)
            .assign(to: &$queue)
        engine.$currentIndex
            .receive(on: DispatchQueue.main)
            .assign(to: &$currentIndex)
        video.$transitionStatus
            .receive(on: DispatchQueue.main)
            .assign(to: &$videoTransitionStatus)
        video.$transitionProgress
            .receive(on: DispatchQueue.main)
            .assign(to: &$videoTransitionProgress)
        video.$availableQualities
            .receive(on: DispatchQueue.main)
            .assign(to: &$availableVideoQualities)
        video.$selectedQuality
            .receive(on: DispatchQueue.main)
            .assign(to: &$videoQuality)
        engine.videoTransitionHandler = self
        self.video.onIncomingVideoFailed = { [weak self] videoId, _ in
            guard let self, self.videoTransitionStatus != .idle else { return }
            let itemID = self.queue.songs.first { $0.videoId == videoId }?.id
            self.engine.cancelVideoTransition()
            if let itemID {
                self.engine.queue.remove(id: itemID)
            }
        }
    }

    func play(_ song: Song) {
        engine.play(song)
        loadLyrics(for: song)
    }

    func playQueue(_ songs: [Song], startingAt index: Int = 0) {
        engine.playQueue(songs, startingAt: index)
        if let song = songs[safe: index] { loadLyrics(for: song) }
    }

    func togglePlay() { engine.togglePlay() }
    func pause() { engine.pause() }
    func resume() { engine.resume() }
    func next() { engine.next() }
    func previous() { engine.previous() }
    func seek(to time: TimeInterval) { engine.seek(to: time) }
    func setVolume(_ value: Double) { engine.setVolume(value) }
    func toggleShuffle() { engine.toggleShuffle() }
    func cycleRepeatMode() { engine.cycleRepeatMode() }
    func addToQueue(_ song: Song) { engine.addToQueue(song) }
    func removeFromQueue(id: UUID) { engine.removeFromQueue(id: id) }
    func moveQueueItem(from source: IndexSet, to destination: Int) {
        engine.moveQueueItem(from: source, to: destination)
    }
    func clearQueue() { engine.clearQueue() }
    func playQueueItem(at index: Int) {
        engine.playQueueItem(at: index)
        if let song = queue[safe: index] { loadLyrics(for: song) }
    }

    func selectVideoQuality(_ quality: VideoQuality) {
        video.selectQuality(quality)
    }

    func startVideoTransition(to song: Song) {
        video.startTransition(to: song, position: engine.currentTime, isPlaying: engine.isPlaying)
    }

    func cancelVideoTransition() {
        video.cancelTransition()
    }

    private func loadLyrics(for song: Song) {
        lyricsTask?.cancel()
        lyrics = []
        isLyricsLoading = true
        lyricsTask = Task { [weak self] in
            guard let self else { return }
            do {
                let lines = try await lyricsRepository.lyrics(for: song)
                guard !Task.isCancelled else { return }
                self.lyrics = lines
            } catch {
                guard !Task.isCancelled else { return }
                self.lyrics = []
            }
            self.isLyricsLoading = false
        }
    }
}

extension PlayerController: VideoTransitionHandling {
    func beginVideoTransition(to song: Song, position: TimeInterval, isPlaying: Bool) {
        video.startTransition(to: song, position: position, isPlaying: isPlaying)
    }

    func finishVideoTransition(song: Song, position: TimeInterval, isPlaying: Bool) {
        video.finishTransition(song: song, position: position, isPlaying: isPlaying)
    }

    func cancelVideoTransition() {
        video.cancelTransition()
    }
}
