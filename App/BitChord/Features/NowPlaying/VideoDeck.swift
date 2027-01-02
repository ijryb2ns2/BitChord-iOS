import AVFoundation
import BitChordCore
import Observation
import StreamResolution
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The picture that follows the sound.
///
/// One `AVPlayer` holds the video rendition of the current track, muted, and a quarter-second loop
/// pulls it back to the audio engine's clock. Audio is the master because that is what the listener
/// is actually hearing: the engine owns the tap, the resampler and the crossfade, and the picture
/// has nothing to contribute but a frame. This is also where the PC deck landed (`videoDeck.ts`):
/// a jump past 0.35 s is a seek, anything smaller is nudged with playback rate, and a tenth of a
/// second apart is close enough to leave alone.
@MainActor
@Observable
final class VideoDeck {
    /// Drift past this is dealt with by seeking rather than by bending time.
    static let seekThreshold: TimeInterval = 0.35
    /// Drift past this, under the seek threshold, is corrected by running the picture slightly
    /// slow or fast. Two percent is below where a frame sequence reads as stuttering.
    static let nudgeThreshold: TimeInterval = 0.02
    static let nudgeRate: Float = 0.1
    static let tick: Duration = .milliseconds(250)
    /// The tallest rung iOS can decode: AVPlayer demuxes neither VP9 nor AV1, and YouTube stops
    /// serving H.264 above 1080p in any case. The mini surface is a byte question rather than a
    /// decoder one, so it asks for a rung of its own (``AppModel/miniVideoDeck``) rather than
    /// shrinking this one's frames.
    static let maxHeight = 720

    /// This deck's own ceiling: the player's is 720, the mini bar's is 144. Changeable while the
    /// player is open — the height is baked into the URL YouTube hands out, so a new rung means
    /// asking again rather than re-filtering what is already loaded.
    private(set) var maxHeight: Int

    init(maxHeight: Int = VideoDeck.maxHeight) {
        self.maxHeight = maxHeight
    }

    /// Whether a picture is up. Views read this to decide whether to open the video surface or
    /// leave the artwork in place.
    private(set) var isShowing = false
    /// Why there is no picture, when there was supposed to be one.
    private(set) var failure: String?
    /// The item's own failures, for the same reason.
    private(set) var itemFailed = false
    /// The picture's height as the ladder reported it, for the quality badge.
    private(set) var videoHeight: Int?
    /// What the stage should say while the picture is not up yet ("Loading video…"), or the
    /// failure once one happened. A stage that is merely black says nothing, which is how a
    /// stream that never opens read as a broken screen.
    private(set) var stageNote: String?
    /// Whether frames can be drawn: an item is loaded and ready, not merely requested.
    var showsFrames: Bool { isShowing && stageNote == nil }

    let player = AVPlayer()

    private var resolver: StreamResolver?
    private var loadedVideoId: String?
    private var syncTask: Task<Void, Never>?
    /// Whether the quarter-second loop is running. A deck warmed from the mini bar has its item
    /// already, so opening the player only has to start the loop.
    private var isFollowing = false

    func attach(_ resolver: StreamResolver) {
        self.resolver = resolver
    }

    /// Follow the track the controller is on: open its picture when it has one, and close the
    /// last one when it does not. Cheap to call repeatedly — a track already loaded is left alone.
    func track(_ song: Song?, following controller: PlayerController, keepItemWhenHidden: Bool = false) async {
        guard let song, song.isVideo else {
            // A song: the picture stops following but keeps its loaded item (a parked video the
            // listener may switch straight back to), instead of resolving and buffering it again.
            standDown()
            return
        }
        if song.videoId == loadedVideoId, let item = player.currentItem, item.status != .failed {
            if !isFollowing { startFollowing(controller) }
            return
        }
        guard let resolver else {
            failure = "No stream resolver attached"
            return
        }
        loadedVideoId = song.videoId
        failure = nil
        itemFailed = false
        isShowing = true
        stageNote = "Loading video…"
        // A rung already resolved for this track (the prefetch while the song played as audio, or
        // the bar's own prepare) opens straight away: going through 144p first only to swap it a
        // moment later read as the stage loading twice.
        if maxHeight > 144, let full = await resolver.cachedVideo(song.videoId, height: maxHeight) {
            guard loadedVideoId == song.videoId else { return }
            videoHeight = full.videoHeight
            player.replaceCurrentItem(with: AVPlayerItem(asset: asset(for: full)))
            player.isMuted = true
            startFollowing(controller)
            return
        }
        do {
            // The small rung first: 144p is a few hundred kilobytes and puts a frame up in a
            // second or two, where the full rung's resolve and buffer is what made the stage sit
            // black until the chorus was over. The wanted height follows behind and swaps in.
            let quick = try await resolver.resolveVideo(song.videoId, maxHeight: 144)
            guard loadedVideoId == song.videoId else { return }
            videoHeight = quick.videoHeight
            player.replaceCurrentItem(with: AVPlayerItem(asset: asset(for: quick)))
            player.isMuted = true
            startFollowing(controller)
            Task { [weak self] in
                guard let self, self.maxHeight > 144 else { return }
                guard let full = try? await resolver.resolveVideo(song.videoId, maxHeight: self.maxHeight) else { return }
                guard self.loadedVideoId == song.videoId, self.player.currentItem != nil,
                      self.maxHeight > 144 else { return }
                let at = self.player.currentTime().seconds
                self.videoHeight = full.videoHeight
                self.player.replaceCurrentItem(with: AVPlayerItem(asset: self.asset(for: full)))
                self.player.isMuted = true
                if at.isFinite, at > 0 {
                    self.player.seek(to: CMTime(seconds: at, preferredTimescale: 600),
                                     toleranceBefore: .zero, toleranceAfter: .zero,
                                     completionHandler: { _ in })
                }
            }
            return
        } catch {
            // Fall through to the plain resolve, which walks the ladder on its own.
        }
        do {
            let stream = try await resolver.resolveVideo(song.videoId, maxHeight: maxHeight)
            guard loadedVideoId == song.videoId else { return }
            videoHeight = stream.videoHeight
            player.replaceCurrentItem(with: AVPlayerItem(asset: asset(for: stream)))
            player.isMuted = true
            startFollowing(controller)
        } catch {
            isShowing = false
            loadedVideoId = nil
            failure = error.localizedDescription
            stageNote = error.localizedDescription
        }
    }

    /// Fetch the picture while the player is still the mini bar's. The bar's own deck asks for
    /// 144p and lands in a second; this one asks for 720p, and doing that only once the player is
    /// opened is what made the stage sit black for so long. The loop is not started here — the
    /// picture waits at the audio's second until the player owns it.
    func prepare(_ song: Song?, following controller: PlayerController) async {
        guard let resolver else { return }
        guard let song, song.isVideo else {
            // The track is a song: the deck stands down but keeps its parked item.
            if !isFollowing, loadedVideoId != nil, player.currentItem == nil { teardown() }
            return
        }
        guard song.videoId != loadedVideoId else { return }
        loadedVideoId = song.videoId
        failure = nil
        itemFailed = false
        stageNote = nil
        do {
            let stream = try await resolver.resolveVideo(song.videoId, maxHeight: maxHeight)
            guard loadedVideoId == song.videoId else { return }
            videoHeight = stream.videoHeight
            player.replaceCurrentItem(with: AVPlayerItem(asset: asset(for: stream)))
            player.isMuted = true
            isShowing = true
            let at = controller.position
            if at.isFinite, at > 0 {
                player.seek(to: CMTime(seconds: at, preferredTimescale: 600),
                            toleranceBefore: .zero, toleranceAfter: .zero,
                            completionHandler: { _ in })
            }
        } catch {
            loadedVideoId = nil
        }
    }

    /// Re-resolve the same track at another rung and carry on from the same second. Called from the
    /// player's quality menu: the stream URL names one height, so the deck re-asks the resolver.
    func changeQuality(to height: Int, song: Song?, following controller: PlayerController) async {
        guard height != maxHeight, let song, let resolver else { return }
        let at = player.currentTime().seconds
        // The old item keeps playing while the new rung is fetched: tearing the deck down first
        // blanked the stage for as long as the resolve took, which is what made a quality change
        // look like a black screen.
        do {
            let stream = try await resolver.resolveVideo(song.videoId, maxHeight: height)
            guard loadedVideoId == song.videoId else { return }
            maxHeight = height
            videoHeight = stream.videoHeight
            stageNote = "Loading video…"
            player.replaceCurrentItem(with: AVPlayerItem(asset: asset(for: stream)))
            player.isMuted = true
            if at.isFinite, at > 0 {
                player.seek(to: CMTime(seconds: at, preferredTimescale: 600),
                            toleranceBefore: .zero, toleranceAfter: .zero,
                            completionHandler: { _ in })
            }
            isShowing = true
            startFollowing(controller)
        } catch {
            stageNote = "This rung didn't load: \(error.localizedDescription)"
        }
    }

    /// Drop the picture, e.g. when the listener turns video off or the track is audio-only.
    /// What the badge over the picture says: the height YouTube served, or the cap when it did
    /// not name one.
    var qualityLabel: String {
        if let videoHeight { return "\(videoHeight)p" }
        return "≤\(maxHeight)p"
    }

    /// The player sheet closed. The picture stops following the sound and pauses, but the loaded
    /// item stays: reopening the same track (or the bar's prepare) picks the same frames up
    /// instead of resolving and buffering the video again.
    func park() {
        syncTask?.cancel()
        syncTask = nil
        isFollowing = false
        player.pause()
    }

    /// Stops following and pauses, keeping whatever picture is loaded and which track it is:
    /// while a song plays (or the sheet is down) the next ask for the same video finds it here.
    func standDown() {
        syncTask?.cancel()
        syncTask = nil
        isFollowing = false
        player.pause()
        isShowing = player.currentItem != nil
        stageNote = nil
    }

    func teardown(keepItem: Bool = false) {
        syncTask?.cancel()
        syncTask = nil
        isFollowing = false
        player.pause()
        if keepItem {
            // The bar's tile is hidden behind the open player: keep the already fetched item so
            // the moment the sheet closes it reappears on the same frame, instead of resolving a
            // fresh rung and going black while it looks again.
            isShowing = player.currentItem != nil
            stageNote = nil
            return
        }
        player.replaceCurrentItem(with: nil)
        isShowing = false
        loadedVideoId = nil
        itemFailed = false
        videoHeight = nil
        stageNote = nil
    }

    // MARK: - Clock

    private func startFollowing(_ controller: PlayerController) {
        syncTask?.cancel()
        isFollowing = true
        syncTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.tick)
                guard let self else { return }
                self.align(to: controller)
            }
        }
    }

    /// One quarter-second's worth of correction.
    private func align(to controller: PlayerController) {
        updateStageNote()
        guard player.currentItem != nil else { return }
        if controller.isPlaying {
            if player.rate == 0 { player.play() }
        } else if player.rate != 0 {
            player.pause()
        }
        let drift = player.currentTime().seconds - controller.position
        guard drift.isFinite else { return }
        if abs(drift) > Self.seekThreshold {
            player.seek(to: CMTime(seconds: controller.position, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
            if player.rate != 1 { player.rate = 1 }
        } else if controller.isPlaying, abs(drift) > Self.nudgeThreshold {
            player.rate = drift > 0 ? 1 - Self.nudgeRate : 1 + Self.nudgeRate
        } else if player.rate != 1, controller.isPlaying {
            player.rate = 1
        }
    }

    /// The item's own state, as one line for the stage: silence while it is up, a plain
    /// "Loading" before it, and the error it died of instead of an endless black rectangle.
    private func updateStageNote() {
        guard failure == nil else {
            if stageNote != failure { stageNote = failure }
            return
        }
        guard isShowing, let item = player.currentItem else { return }
        switch item.status {
        case .readyToPlay:
            if stageNote != nil { stageNote = nil }
        case .failed:
            itemFailed = true
            let why = item.error?.localizedDescription ?? "This video didn't load"
            if stageNote != why { stageNote = why }
        default:
            if stageNote == nil { stageNote = "Loading video…" }
        }
    }

    private func asset(for stream: ResolvedYouTubeStream) -> AVURLAsset {
        #if os(iOS)
        // googlevideo compares the request with the client that minted the URL; without these
        // headers the fetch is a 403 regardless of how fresh the URL is.
        return AVURLAsset(url: stream.url, options: ["AVURLAssetHTTPHeaderFieldsKey": stream.mediaHeaders])
        #else
        return AVURLAsset(url: stream.url)
        #endif
    }
}

#if canImport(UIKit)
/// The layer-backed view the deck's player draws into.
struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer
    /// Letterboxed by default; the wide stage fills its window instead, so the picture reaches
    /// every edge rather than standing between two black bars.
    var fill = false

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PlayerLayerView, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
        let gravity: AVLayerVideoGravity = fill ? .resizeAspectFill : .resizeAspect
        if uiView.playerLayer.videoGravity != gravity { uiView.playerLayer.videoGravity = gravity }
    }
}

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    init() {
        super.init(frame: .zero)
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = UIColor.black.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
#endif
