import Foundation

/// A crossfade target that can provide the next item and apply the finished transition.
public protocol CrossfadeHost: AnyObject {
    func crossfadeNextItem() -> PlayableItem?
    func applyCrossfade(to item: PlayableItem, at position: TimeInterval, playWhenReady: Bool)
    func crossfadeCurrentPosition() -> TimeInterval
    func crossfadeCurrentDuration() -> TimeInterval
    func crossfadeShouldPlay() -> Bool
}

/// Handles a timed overlap between two items. The engine keeps the old and new players alive until
/// the fade completes; the host applies the new item at the end so queue state stays coherent.
public final class CrossfadeController {
    public enum State: Equatable {
        case idle
        case fading(progress: Double)
        case finished
    }

    public weak var host: CrossfadeHost?
    public var duration: TimeInterval = 8
    public var enabled = true
    public var state: State = .idle
    public var progress: Double = 0
    public var pendingItem: PlayableItem?
    public var videoTransitionHandler: VideoTransitionHandling?

    private var timer: Timer?
    private var startedAt: Date?
    private var startPosition: TimeInterval = 0
    private var startDuration: TimeInterval = 0
    private var nextPlayer: AudioPlayer?
    private var oldPlayer: AudioPlayer?
    private var pendingPlayWhenReady = false
    private var pendingStartPosition: TimeInterval = 0
    private var started = false
    private var finished = false

    public init(host: CrossfadeHost) {
        self.host = host
    }

    public var isCrossfading: Bool {
        if case .fading = state { return true }
        return false
    }

    public func start(to item: PlayableItem, duration: TimeInterval? = nil) {
        guard enabled, !isCrossfading else { return }
        let fade = max(0.5, duration ?? self.duration)
        guard fade > 0, let host else { return }
        pendingItem = item
        pendingPlayWhenReady = host.crossfadeShouldPlay()
        pendingStartPosition = 0
        startPosition = host.crossfadeCurrentPosition()
        startDuration = host.crossfadeCurrentDuration()
        startedAt = Date()
        progress = 0
        state = .fading(progress: 0)
        started = false
        finished = false
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    public func cancel() {
        timer?.invalidate()
        timer = nil
        pendingItem = nil
        nextPlayer = nil
        oldPlayer = nil
        startedAt = nil
        progress = 0
        state = .idle
    }

    public func finish() {
        guard let item = pendingItem, let host else {
            cancel()
            return
        }
        timer?.invalidate()
        timer = nil
        let play = pendingPlayWhenReady
        let position = pendingStartPosition
        host.applyCrossfade(to: item, at: position, playWhenReady: play)
        pendingItem = nil
        nextPlayer = nil
        oldPlayer = nil
        progress = 1
        state = .finished
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard self?.state == .finished else { return }
            self?.state = .idle
            self?.progress = 0
        }
    }

    public func setProgress(_ value: Double) {
        progress = min(1, max(0, value))
        if case .fading = state { state = .fading(progress: progress) }
    }

    private func tick() {
        guard let startedAt else { return }
        let elapsed = Date().timeIntervalSince(startedAt)
        let fade = max(0.5, duration)
        let value = min(1, elapsed / fade)
        setProgress(value)
        if !started, value >= 0.08, let item = pendingItem, let host {
            started = true
            beginNext(item: item, host: host)
        }
        if value >= 1 {
            finish()
        }
    }

    private func beginNext(item: PlayableItem, host: CrossfadeHost) {
        // The old player is the engine's active player. Keep it playing while the next one starts.
        oldPlayer = host as? AudioPlayer
        let next = AudioPlayer()
        nextPlayer = next
        next.load(item, startingAt: pendingStartPosition, playWhenReady: pendingPlayWhenReady)
        next.setVolume(0)
        next.play()
        videoTransitionHandler?.prepareIncomingVideo(for: item, position: pendingStartPosition, isPlaying: pendingPlayWhenReady)
    }

    public func updateVolumes() {
        guard isCrossfading else {
            oldPlayer?.setVolume(1)
            nextPlayer?.setVolume(0)
            return
        }
        let eased = progress * progress * (3 - 2 * progress)
        oldPlayer?.setVolume(1 - eased)
        nextPlayer?.setVolume(eased)
    }

    deinit {
        timer?.invalidate()
    }
}
