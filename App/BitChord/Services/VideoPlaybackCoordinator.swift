import Foundation
import BitChordCore
import Combine

@MainActor
final class VideoPlaybackCoordinator: ObservableObject {
    enum Status: Equatable {
        case idle
        case preparing
        case transitioning(progress: Double)
        case ready
        case failed
    }

    @Published var status: Status = .idle
    @Published var currentVideoId: String?
    @Published var incomingVideoId: String?
    @Published var currentStream: ResolvedVideoStream?
    @Published var incomingStream: ResolvedVideoStream?
    @Published var currentPosition: TimeInterval = 0
    @Published var isPlaying = false

    private let resolver: VideoStreamResolving
    private var transitionTask: Task<Void, Never>?
    private var currentPlayer: VideoPlayerControlling?
    private var incomingPlayer: VideoPlayerControlling?

    init(resolver: VideoStreamResolving) {
        self.resolver = resolver
    }

    func attachCurrent(player: VideoPlayerControlling, song: Song, position: TimeInterval, isPlaying: Bool) {
        currentPlayer = player
        currentVideoId = song.videoId
        currentPosition = position
        self.isPlaying = isPlaying
        guard !song.videoId.isEmpty else {
            currentStream = nil
            return
        }
        Task {
            let stream = try await resolver.resolveVideoStream(song.videoId, maxHeight: 1080)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                currentStream = stream
                player.load(stream: stream, position: position, isPlaying: isPlaying)
            }
        }
    }

    func prepareTransition(incoming: PlayableItem, cue: TimeInterval, isPlaying: Bool) {
        guard !incoming.song.videoId.isEmpty else { return }
        incomingVideoId = incoming.song.videoId
        incomingPlayer = nil
        incomingStream = nil
        status = .preparing
        transitionTask?.cancel()
        transitionTask = Task {
            guard let stream = try await resolver.resolveVideoStream(incoming.song.videoId, maxHeight: 1080),
                  !Task.isCancelled else { return }
            await MainActor.run {
                incomingStream = stream
                status = .ready
            }
        }
    }

    func startTransition(incoming: PlayableItem, cue: TimeInterval, isPlaying: Bool) {
        guard let stream = incomingStream else { return }
        incomingVideoId = incoming.song.videoId
        status = .transitioning(progress: 0)
        incomingPlayer?.load(stream: stream, position: cue, isPlaying: isPlaying)
    }

    func updateTransitionProgress(_ progress: Double) {
        status = .transitioning(progress: progress)
    }

    func finishTransition(song: Song, position: TimeInterval, isPlaying: Bool) {
        currentVideoId = song.videoId
        currentPosition = position
        self.isPlaying = isPlaying
        currentStream = incomingStream
        currentPlayer = incomingPlayer
        incomingPlayer = nil
        incomingStream = nil
        incomingVideoId = nil
        status = .idle
    }

    func cancelTransition() {
        transitionTask?.cancel()
        incomingPlayer = nil
        incomingStream = nil
        incomingVideoId = nil
        status = .idle
    }

    func attachIncoming(player: VideoPlayerControlling, stream: ResolvedVideoStream, position: TimeInterval, isPlaying: Bool) {
        incomingPlayer = player
        incomingStream = stream
        player.load(stream: stream, position: position, isPlaying: isPlaying)
    }
}
