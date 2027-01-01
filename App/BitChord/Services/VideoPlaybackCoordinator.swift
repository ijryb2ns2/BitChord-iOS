import Foundation
import AVFoundation
import Combine
import BitChordKit

@MainActor
final class VideoPlaybackCoordinator: NSObject, ObservableObject {
    @Published var currentVideoId: String?
    @Published var state: VideoPlaybackState = .idle
    @Published var transitionStatus: VideoTransitionStatus = .idle
    @Published var transitionProgress: Double = 0
    @Published var availableQualities: [VideoQuality] = []
    @Published var selectedQuality: VideoQuality = .auto
    @Published var isPictureVisible = false

    var onIncomingVideoFailed: ((String, Error) -> Void)?

    private var player: AVPlayer?
    private var layer: AVPlayerLayer?
    private var statusObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var incomingPlayer: AVPlayer?
    private var incomingLayer: AVPlayerLayer?
    private var incomingResolveTask: Task<Void, Never>?
    private var incomingVideoId: String?
    private var incomingCue: TimeInterval = 0
    private var incomingIsPlaying = false
    private var incomingIsSeeking = false
    private var incomingFailedVideoId: String?
    private var preheatTask: Task<Void, Never>?
    private var preheatVideoId: String?
    private var resolver: VideoStreamResolving
    private var lastSyncedPosition: TimeInterval = 0

    init(resolver: VideoStreamResolving) {
        self.resolver = resolver
        super.init()
    }

    func attach(to layer: AVPlayerLayer) {
        self.layer = layer
        layer.player = player
    }

    func detach() {
        layer?.player = nil
        layer = nil
    }

    func play(song: Song, position: TimeInterval = 0, isPlaying: Bool = true) {
        cancelIncoming()
        currentVideoId = song.videoId
        state = .resolving
        lastSyncedPosition = position
        let videoId = song.videoId
        let quality = selectedQuality
        incomingResolveTask = Task { [weak self] in
            do {
                let stream = try await self?.resolver.resolveVideoStream(videoId, maxHeight: quality.maxHeight ?? 1080)
                guard !Task.isCancelled, let self, self.currentVideoId == videoId else { return }
                await MainActor.run {
                    self.attach(stream: stream, position: position, isPlaying: isPlaying)
                }
            } catch {
                guard !Task.isCancelled, let self, self.currentVideoId == videoId else { return }
                self.state = .unavailable(error.localizedDescription)
                self.currentVideoId = nil
            }
        }
    }

    func attach(stream: ResolvedVideoStream, position: TimeInterval, isPlaying: Bool) {
        let item = AVPlayerItem(url: stream.url)
        let player = AVPlayer(playerItem: item)
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
        if isPlaying { player.play() }
        self.player = player
        layer?.player = player
        state = .ready
        isPictureVisible = true
        observe(player: player)
    }

    func pause() { player?.pause() }
    func resume() { player?.play() }
    func seek(to time: TimeInterval) {
        player?.seek(to: CMTime(seconds: time, preferredTimescale: 600))
        lastSyncedPosition = time
    }

    func selectQuality(_ quality: VideoQuality) {
        selectedQuality = quality
        guard let videoId = currentVideoId else { return }
        play(song: Song(videoId: videoId, title: "", artist: ""), position: lastSyncedPosition, isPlaying: player?.timeControlStatus == .playing)
    }

    func preheat(videoId: String) {
        guard preheatVideoId != videoId else { return }
        preheatVideoId = videoId
        preheatTask?.cancel()
        preheatTask = Task { [weak self] in
            _ = try await self?.resolver.resolveVideoStream(videoId, maxHeight: 1080)
        }
    }

    func startTransition(to song: Song, position: TimeInterval, isPlaying: Bool) {
        guard let videoId = incoming.song?.videoId, !videoId.isEmpty else { return }
        guard incomingVideoId != videoId else {
            transitionStatus = .ready
            return
        }
        cancelIncoming()
        incomingVideoId = videoId
        incomingCue = position
        incomingIsPlaying = isPlaying
        transitionStatus = .resolving
        transitionProgress = 0
        incomingResolveTask = Task { [weak self] in
            do {
                guard let stream = try await self?.resolver.resolveVideoStream(videoId, maxHeight: 1080) else { return }
                guard !Task.isCancelled, let self, self.incomingVideoId == videoId else { return }
                await MainActor.run {
                    self.attachIncoming(stream: stream, position: cue, isPlaying: isPlaying)
                }
            } catch {
                guard !Task.isCancelled, let self, self.incomingVideoId == videoId else { return }
                self.incomingFailedVideoId = videoId
                self.transitionStatus = .failed
                self.onIncomingVideoFailed?(videoId, error)
            }
        }
    }

    func finishTransition(song: Song, position: TimeInterval, isPlaying: Bool) {
        guard !song.videoId.isEmpty, incomingVideoId == song.videoId else {
            cancelTransition()
            return
        }
        let videoId = song.videoId
        let incomingPlayer = incomingLayer?.player
        let incoming = incomingLayer
        cancelIncoming(removeLayer: false)
        if let incoming, let incomingPlayer {
            detachPlayer()
            player = incomingPlayer
            layer = incoming
            currentVideoId = videoId
            state = .ready
            lastSyncedPosition = position
            if isPlaying { incomingPlayer.play() }
        } else {
            play(song: song, position: position, isPlaying: isPlaying)
        }
        incomingVideoId = nil
        incomingLayer = nil
        incomingCue = 0
        incomingIsPlaying = false
        incomingIsSeeking = false
        transitionProgress = 0
    }

    func cancelTransition() {
        cancelPreheat()
        resolveTask?.cancel()
        detachPlayer()
        currentVideoId = song.videoId
        state = .resolving
        lastSyncedPosition = position

        let videoId = song.videoId
        resolveTask = Task { [weak self] in
            do {
                guard let stream = try await self?.resolver.resolveVideoStream(videoId, maxHeight: 1080),
                      !Task.isCancelled,
                      let self,
                      self.currentVideoId == videoId else { return }
                self.attach(stream: stream, position: position, isPlaying: isPlaying)
            } catch {
                guard !Task.isCancelled, let self, self.currentVideoId == videoId else { return }
                self.failedVideoId = videoId
                self.state = .unavailable(error.localizedDescription)
                self.currentVideoId = nil
            }
        }
    }

    private func attachIncoming(stream: ResolvedVideoStream, position: TimeInterval, isPlaying: Bool) {
        let item = AVPlayerItem(url: stream.url)
        let player = AVPlayer(playerItem: item)
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
        if isPlaying { player.play() }
        incomingPlayer = player
        incomingLayer = AVPlayerLayer(player: player)
        transitionStatus = .ready
    }

    private func observe(player: AVPlayer) {
        statusObserver?.invalidate()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        statusObserver = player.observe(\.status) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                if player.status == .readyToPlay { self.state = .ready }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleEnded() }
        }
    }

    private func handleEnded() {
        state = .ended
    }

    private func cancelIncoming() {
        incomingResolveTask?.cancel()
        incomingResolveTask = nil
        incomingPlayer?.pause()
        incomingPlayer = nil
        incomingLayer = nil
        incomingVideoId = nil
        incomingFailedVideoId = nil
        transitionStatus = .idle
        transitionProgress = 0
    }

    private func cancelPreheat() {
        preheatTask?.cancel()
        preheatTask = nil
        preheatVideoId = nil
    }

    private func detachPlayer() {
        statusObserver?.invalidate()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        statusObserver = nil
        endObserver = nil
        player?.pause()
        player = nil
        layer = nil
        cancelIncoming()
    }
}

public protocol VideoStreamResolving: Sendable {
    func resolveVideoStream(_ videoId: String, maxHeight: Int) async throws -> ResolvedVideoStream
}

extension StreamResolver: VideoStreamResolving {}

struct NullVideoStreamResolver: VideoStreamResolving {
    func resolveVideoStream(_ videoId: String, maxHeight: Int) async throws -> ResolvedVideoStream {
        throw URLError(.unsupportedURL)
    }
}
