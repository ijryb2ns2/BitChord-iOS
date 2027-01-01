import AVFoundation
import BitChordCore
import Playback
import StreamResolution
import UIKit

/// Owns the optional picture layer for a music-video row.
///
/// Audio still goes through the existing engine, cache, analysis and Automix pipeline. This
/// coordinator only resolves a separate video-only URL and mirrors the engine's transport state.
/// A failed or unsupported picture stream never stops audio playback.
@MainActor
final class VideoPlaybackCoordinator: NSObject, ObservableObject {
    enum State: Equatable {
        case idle
        case resolving
        case ready
        case unavailable(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var currentVideoId: String?
    @Published private(set) var player: AVPlayer?
    @Published private(set) var layer: AVPlayerLayer?
    @Published private(set) var incomingVideoId: String?
    @Published private(set) var incomingLayer: AVPlayerLayer?
    @Published private(set) var transitionProgress: Double = 0
    var onIncomingVideoFailed: ((String, Error?) -> Void)?

    private let resolver: any VideoStreamResolving
    private var resolveTask: Task<Void, Never>?
    private var incomingResolveTask: Task<Void, Never>?
    private var preheatTask: Task<Void, Never>?
    private var preheatVideoId: String?
    private var statusObserver: NSKeyValueObservation?
    private var incomingStatusObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var incomingEndObserver: NSObjectProtocol?
    private var isSeeking = false
    private var incomingIsSeeking = false
    private var lastSyncedPosition: TimeInterval = 0
    private var incomingCue: TimeInterval = 0
    private var incomingIsPlaying = false
    private var failedVideoId: String?
    private var incomingFailedVideoId: String?

    init(resolver: any VideoStreamResolving) {
        self.resolver = resolver
        super.init()
    }

    deinit {
        resolveTask?.cancel()
        incomingResolveTask?.cancel()
        statusObserver?.invalidate()
        incomingStatusObserver?.invalidate()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let incomingEndObserver { NotificationCenter.default.removeObserver(incomingEndObserver) }
    }

    func stop() {
        resolveTask?.cancel()
        resolveTask = nil
        cancelPreheat()
        detachPlayer()
        currentVideoId = nil
        failedVideoId = nil
        state = .idle
        lastSyncedPosition = 0
    }

    /// Resolves an upcoming video without attaching a player or changing the visible state.
    /// The resolver's own cache and in-flight coalescing make a later playback request cheap.
    func preheat(videoId: String) {
        guard preheatVideoId != videoId else { return }
        cancelPreheat()
        preheatVideoId = videoId
        preheatTask = Task { [weak self] in
            do {
                _ = try await self?.resolver.resolveVideoStream(videoId, maxHeight: 1080)
                guard !Task.isCancelled else { return }
                self?.preheatTask = nil
                self?.preheatVideoId = nil
            } catch is CancellationError {
                // Replaced by a newer upcoming track or playback stopped.
            } catch {
                guard !Task.isCancelled else { return }
                self?.preheatTask = nil
                self?.preheatVideoId = nil
            }
        }
    }

    func cancelPreheat() {
        preheatTask?.cancel()
        preheatTask = nil
        preheatVideoId = nil
    }

    func prepareTransition(incoming: PlayableItem, cue: TimeInterval, isPlaying: Bool) {
        guard let videoId = incoming.song?.videoId, !videoId.isEmpty else { return }
        guard incomingVideoId != videoId else {
            incomingCue = cue
            incomingIsPlaying = isPlaying
            return
        }
        cancelIncoming()
        incomingVideoId = videoId
        incomingCue = cue
        incomingIsPlaying = isPlaying
        incomingFailedVideoId = nil
        incomingResolveTask = Task { [weak self] in
            do {
                guard let stream = try await self?.resolver.resolveVideoStream(videoId, maxHeight: 1080),
                      !Task.isCancelled,
                      let self,
                      self.incomingVideoId == videoId else { return }
                await MainActor.run {
                    self.attachIncoming(stream: stream, position: cue, isPlaying: isPlaying)
                }
            } catch {
                guard !Task.isCancelled, let self, self.incomingVideoId == videoId else { return }
                self.incomingFailedVideoId = videoId
                self.cancelIncoming()
                self.onIncomingVideoFailed?(videoId, error)
            }
        }
    }

    func startTransition(incoming: PlayableItem, cue: TimeInterval, isPlaying: Bool) {
        guard let videoId = incoming.song?.videoId, incomingVideoId == videoId else { return }
        let targetCue = max(0, cue)
        let shouldSeek = abs(targetCue - incomingCue) > 0.05
        incomingCue = targetCue
        incomingIsPlaying = isPlaying
        guard let incomingPlayer = incomingLayer?.player else { return }
        let start = {
            if isPlaying { incomingPlayer.play() }
        }
        guard shouldSeek else {
            start()
            return
        }
        incomingPlayer.seek(to: CMTime(seconds: targetCue, preferredTimescale: 600)) { finished in
            guard finished else { return }
            start()
        }
    }

    func updateTransitionProgress(_ progress: Double) {
        guard incomingVideoId != nil else { return }
        transitionProgress = min(max(progress, 0), 1)
    }

    func finishTransition(song: Song, position: TimeInterval, isPlaying: Bool) {
        let videoId = song.videoId
        guard !videoId.isEmpty, incomingVideoId == videoId else {
            cancelTransition()
            return
        }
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
        cancelIncoming()
        transitionProgress = 0
    }

    func play(song: Song, position: TimeInterval, isPlaying: Bool) {
        guard song.isVideo else {
            stop()
            return
        }
        guard currentVideoId != song.videoId else {
            sync(position: position, isPlaying: isPlaying)
            return
        }
        // Checkpoints and transport callbacks can arrive repeatedly for the same failed row.
        // Keep the failure sticky until a real track/version change or an explicit retry.
        guard failedVideoId != song.videoId else { return }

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

    func sync(position: TimeInterval, isPlaying: Bool) {
        guard let player, currentVideoId != nil else { return }
        lastSyncedPosition = position

        if isPlaying, player.timeControlStatus != .playing {
            player.play()
        } else if !isPlaying, player.timeControlStatus == .playing {
            player.pause()
        }

        // Avoid repeated seeks while the engine is reporting a position that has not caught up yet.
        guard !isSeeking else { return }
        let current = CMTimeGetSeconds(player.currentTime())
        guard abs(current - position) > 0.35 else { return }
        seek(to: position)
    }

    func seek(to position: TimeInterval) {
        guard let player else { return }
        isSeeking = true
        let time = CMTime(seconds: max(0, position), preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                self?.isSeeking = false
            }
        }
        lastSyncedPosition = position
    }

    private func attach(stream: ResolvedVideoStream, position: TimeInterval, isPlaying: Bool) {
        let headers = stream.mediaHeaders
        let asset = AVURLAsset(url: stream.url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        player.actionAtItemEnd = AVPlayer.ActionAtItemEnd.pause
        self.player = player
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = AVLayerVideoGravity.resizeAspectFill
        layer.backgroundColor = UIColor.black.cgColor
        self.layer = layer

        statusObserver = item.observe(\AVPlayerItem.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                if item.status == .failed {
                    self.failedVideoId = self.currentVideoId
                    self.state = .unavailable(item.error?.localizedDescription ?? "Video unavailable")
                    self.currentVideoId = nil
                } else if item.status == .readyToPlay {
                    self.failedVideoId = nil
                    self.state = .ready
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.player?.pause()
            }
        }

        let time = CMTime(seconds: max(0, position), preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isSeeking = false
                if isPlaying { player.play() }
            }
        }
        // The layer exists before the item is ready, but the picture is not safe to show yet.
        // Keep resolving until the status observer reports readyToPlay; a later failure still
        // moves to unavailable and leaves audio playback untouched.
        state = .resolving
    }

    private func attachIncoming(stream: ResolvedVideoStream, position: TimeInterval, isPlaying: Bool) {
        guard let videoId = incomingVideoId else { return }
        let asset = AVURLAsset(url: stream.url, options: ["AVURLAssetHTTPHeaderFieldsKey": stream.mediaHeaders])
        let item = AVPlayerItem(asset: asset)
        let incomingPlayer = AVPlayer(playerItem: item)
        incomingPlayer.automaticallyWaitsToMinimizeStalling = true
        incomingPlayer.actionAtItemEnd = AVPlayer.ActionAtItemEnd.pause
        let incomingLayer = AVPlayerLayer(player: incomingPlayer)
        incomingLayer.videoGravity = AVLayerVideoGravity.resizeAspectFill
        incomingLayer.backgroundColor = UIColor.black.cgColor
        self.incomingLayer = incomingLayer

        incomingStatusObserver = item.observe(\AVPlayerItem.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                if item.status == .failed {
                    self.incomingFailedVideoId = videoId
                    let error = item.error
                    self.cancelIncoming()
                    self.onIncomingVideoFailed?(videoId, error)
                }
            }
        }
        incomingEndObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.incomingLayer?.player?.pause()
            }
        }

        let time = CMTime(seconds: max(0, position), preferredTimescale: 600)
        incomingPlayer.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard finished, let self, self.incomingVideoId == videoId else { return }
                self.incomingIsSeeking = false
                if self.incomingIsPlaying { incomingPlayer.play() }
            }
        }
    }

    private func cancelIncoming(removeLayer: Bool = true) {
        incomingResolveTask?.cancel()
        incomingResolveTask = nil
        incomingStatusObserver?.invalidate()
        incomingStatusObserver = nil
        if let incomingEndObserver { NotificationCenter.default.removeObserver(incomingEndObserver) }
        incomingEndObserver = nil
        incomingLayer?.player?.pause()
        if removeLayer { incomingLayer = nil }
        incomingVideoId = nil
        incomingCue = 0
        incomingIsPlaying = false
        incomingIsSeeking = false
        incomingFailedVideoId = nil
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

/// The video-only resolver surface used by the picture layer.
public protocol VideoStreamResolving: Sendable {
    func resolveVideoStream(_ videoId: String, maxHeight: Int) async throws -> ResolvedVideoStream
}

extension StreamResolver: VideoStreamResolving {}

/// Tests and call sites that do not configure the picture layer fail closed without network work.
struct NullVideoStreamResolver: VideoStreamResolving {
    func resolveVideoStream(_ videoId: String, maxHeight: Int) async throws -> ResolvedVideoStream {
        throw URLError(.unsupportedURL)
    }
}
