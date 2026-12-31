import BitChordCore
import Playback
import PlaybackQueue
import SwiftUI

struct LandscapePlayer: View {
    @Environment(AppModel.self) private var app
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(NowPlayingModel.self) private var model
    @Environment(NavigationRouter.self) private var router
    @Environment(ToastCenter.self) private var toast
    @Environment(SheetDismissal.self) private var dismiss
    @Environment(NowPlayingLayout.self) private var layout
    @Environment(NowPlayingMotion.self) private var motion
    @Environment(NowPlayingArtwork.self) private var artwork
    @Environment(NowPlayingScrubber.self) private var scrubber
    @Environment(NowPlayingVolume.self) private var volume
    @Environment(NowPlayingQueue.self) private var queue
    @Environment(NowPlayingLyrics.self) private var lyrics
    @Environment(NowPlayingVideo.self) private var video
    @Environment(NowPlayingAutomix.self) private var automix
    @Environment(NowPlayingParty.self) private var party
    @Environment(NowPlayingSleep.self) private var sleep
    @Environment(NowPlayingQuality.self) private var quality
    @Environment(NowPlayingTransitions.self) private var transitions
    @Environment(NowPlayingShare.self) private var share
    @Environment(NowPlayingCanvas.self) private var canvas
    @Environment(NowPlayingBackground.self) private var background
    @Environment(NowPlayingCover.self) private var cover
    @Environment(NowPlayingFavorites.self) private var favorites
    @Environment(NowPlayingActions.self) private var actions
    @Environment(NowPlayingHistory.self) private var history
    @Environment(NowPlayingPresentation.self) private var presentation
    @Environment(NowPlayingSafeArea.self) private var safeArea
    @Environment(NowPlayingGestures.self) private var gestures
    @Environment(NowPlayingChrome.self) private var chrome
    @Environment(NowPlayingQueuePanel.self) private var queuePanel
    @Environment(NowPlayingLyricsPanel.self) private var lyricsPanel
    @Environment(NowPlayingArtworkFrame.self) private var artworkFrame
    @Environment(NowPlayingLayoutMetrics.self) private var layoutMetrics
    @Environment(NowPlayingVideoSurface.self) private var videoSurface
    @Environment(NowPlayingAutomixCapsule.self) private var automixCapsule
    @Environment(NowPlayingScrubState.self) private var scrubState
    @Environment(NowPlayingVolumeState.self) private var volumeState
    @Environment(NowPlayingSleepState.self) private var sleepState
    @Environment(NowPlayingVideoState.self) private var videoState
    @Environment(NowPlayingAutomixState.self) private var automixState
    @Environment(NowPlayingLyricsState.self) private var lyricsState
    @Environment(NowPlayingQueueState.self) private var queueState
    @Environment(NowPlayingArtworkState.self) private var artworkState
    @Environment(NowPlayingCanvasState.self) private var canvasState
    @Environment(NowPlayingBackgroundState.self) private var backgroundState
    @Environment(NowPlayingShareState.self) private var shareState
    @Environment(NowPlayingActionState.self) private var actionState
    @Environment(NowPlayingHistoryState.self) private var historyState
    @Environment(NowPlayingQualityState.self) private var qualityState
    @Environment(NowPlayingTransitionState.self) private var transitionState
    @Environment(NowPlayingPartyState.self) private var partyState
    @Environment(NowPlayingFavoritesState.self) private var favoritesState
    @Environment(NowPlayingSleepTimerState.self) private var sleepTimerState
    @Environment(NowPlayingCoverState.self) private var coverState
    @Environment(NowPlayingVideoSurfaceState.self) private var videoSurfaceState
    @Environment(NowPlayingAutomixCapsuleState.self) private var automixCapsuleState
    @Environment(NowPlayingLyricsPanelState.self) private var lyricsPanelState
    @Environment(NowPlayingQueuePanelState.self) private var queuePanelState
    @Environment(NowPlayingArtworkFrameState.self) private var artworkFrameState
    @Environment(NowPlayingLayoutMetricsState.self) private var layoutMetricsState
    @Environment(NowPlayingSafeAreaState.self) private var safeAreaState
    @Environment(NowPlayingGestureState.self) private var gestureState
    @Environment(NowPlayingPresentationState.self) private var presentationState
    @Environment(NowPlayingPaneState.self) private var paneState
    @Environment(NowPlayingControlsState.self) private var controlsState

    let song: Song

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                backgroundLayer(size: size)
                HStack(spacing: 0) {
                    artworkColumn(size: size)
                    mainColumn(size: size)
                }
                .padding(.horizontal, layout.landscapeHorizontalPadding)
                .padding(.top, safeArea.top)
                .padding(.bottom, safeArea.bottom)
            }
            .frame(width: size.width, height: size.height)
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
    }

    private func backgroundLayer(size: CGSize) -> some View {
        ZStack {
            Color.black
            if let image = background.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 42)
                    .opacity(0.34)
                    .scaleEffect(1.15)
            }
            LinearGradient(colors: [.black.opacity(0.72), .black.opacity(0.92)], startPoint: .top, endPoint: .bottom)
        }
    }

    private func artworkColumn(size: CGSize) -> some View {
        let videoReady = song.isVideo && player.video.state == .ready
        return VStack(spacing: 18) {
            Spacer(minLength: 0)
            artworkOverlay(slots: artwork.slots(in: size))
            Spacer(minLength: 0)
        }
        .frame(width: size.width * 0.42)
    }

    private func mainColumn(size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            titleBlock
            scrubber
            controls
            volumeRow
            Spacer(minLength: 0)
            queueAndLyricsButtons
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 24)
    }

    private var header: some View {
        HStack {
            Button {
                presentation.dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(width: 40, height: 40)
                    .background(.white.opacity(0.1), in: Circle())
            }
            Spacer()
            Button {
                actions.openSongActions(song)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(width: 40, height: 40)
                    .background(.white.opacity(0.1), in: Circle())
            }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(song.title)
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
            Text(song.artistNames)
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.68))
                .lineLimit(1)
            if let album = song.album {
                Text(album)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.48))
                    .lineLimit(1)
            }
        }
    }

    private var scrubber: some View {
        ScrubberView(
            position: player.position,
            duration: song.duration,
            isScrubbing: scrubState.isScrubbing,
            onScrub: scrubber.update,
            onEnd: scrubber.commit
        )
    }

    private var controls: some View {
        HStack(spacing: 22) {
            Button { player.skipBack() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.white)
            }
            Button { player.togglePlay() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(.black)
                    .frame(width: 68, height: 68)
                    .background(.white, in: Circle())
            }
            Button { player.skipForward() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.white)
            }
            Spacer()
            Button { queue.toggleShuffle() } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(queue.shuffle ? .white : .white.opacity(0.45))
            }
            Button { queue.toggleRepeat() } label: {
                Image(systemName: repeatIcon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(queue.repeatMode != .off ? .white : .white.opacity(0.45))
            }
        }
        .padding(.vertical, 4)
    }

    private var repeatIcon: String {
        switch queue.repeatMode {
        case .off: return "repeat"
        case .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    private var volumeRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.55))
            Slider(value: Binding(get: { volumeState.value }, set: volume.set))
                .tint(.white)
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.55))
        }
    }

    private var queueAndLyricsButtons: some View {
        HStack(spacing: 14) {
            Button {
                queuePanel.open()
            } label: {
                Label(L10n.tr("queue"), systemImage: "list.bullet")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.white.opacity(0.1), in: Capsule())
            }
            Button {
                lyricsPanel.open()
            } label: {
                Label(L10n.tr("lyrics"), systemImage: "quote.opening")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.white.opacity(0.1), in: Capsule())
            }
            Spacer()
            if automixState.active {
                AutomixCapsule(status: automixState.status)
            }
        }
    }

    private func artworkOverlay(_ slots: [ArtworkSlot]) -> some View {
        let videoReady = song.isVideo && player.video.state == .ready
        return GeometryReader { proxy in
            if let slot = slots.last(where: { $0.surface == .landscape }) {
                let rect = proxy[slot.bounds]
                let image = model.artwork.image ?? PlayerArtworkLoader.standIn(for: song)
                let pose = ArtworkPose(
                    scale: PlayerArtworkPose.landscapeScale(isPlaying: player.playWhenReady, scrubbing: model.scrub.scrubbing),
                    offset: CGSize(width: PlayerSkipSwipe.artworkOffset(translation: model.swipeTranslation), height: 0)
                )
                ZStack {
                    PlayerSleeve(
                        image: image,
                        canvas: model.canvas.canvas,
                        isPlaying: player.isPlaying,
                        pausedForTransition: router.nowPlaying.isMoving,
                        onCanvasRendered: { model.canvas.rendered = $0 }
                    )
                    .docked(open: rect, shape: ArtworkShape(corner: 10, castsShadow: image != nil), pose: pose)
                    .animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.5), value: player.playWhenReady)
                    .animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.5), value: model.scrub.scrubbing)
                    .allowsHitTesting(false)
                    ArtworkFootOverlay(song: song, model: model, rect: rect, pose: pose, visible: !model.panes.panelOpen)
                }
                .opacity(videoReady ? 0 : 1)
                .animation(.easeInOut(duration: 0.28), value: videoReady)
            }
        }
        .ignoresSafeArea()
    }
}
