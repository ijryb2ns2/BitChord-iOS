import BitChordCore
import SwiftUI

// Ports ui/components/MiniPlayer.kt: the frosted bar above the tab bar. The transport carries what
// the desktop bar carries — shuffle, previous, play/pause, next, repeat — around the artwork, a
// horizontal swipe to change track, and a tap that opens Now Playing.
//
// The artwork slot follows the desktop's LCD (app/src/shell/Lcd.tsx): a square 40 pt tile for a
// song, and a 16:9 60×34 tile on black for a music video, which is where a live frame plays once
// the video deck is up.

/// What a horizontal drag on the mini player does when it ends (Android's `miniPlayerTrackSwipe`):
/// left past the threshold is next, right is previous. Deciding on release means one long drag
/// never skips more than one track.
enum MiniPlayerSwipe: Hashable {
    case next
    case previous
    /// Past the threshold while a party host holds the controls: say so rather than skip.
    case blocked
    case none

    /// Android's `TRACK_SWIPE_THRESHOLD`.
    static let threshold: CGFloat = 72

    static func action(forTranslation dx: CGFloat, verticalTranslation dy: CGFloat = 0, locked: Bool, threshold: CGFloat = threshold) -> MiniPlayerSwipe {
        // A mostly vertical drag is someone scrolling the page behind the bar.
        guard abs(dx) > abs(dy) else { return .none }
        let crossed = dx <= -threshold || dx >= threshold
        if locked { return crossed ? .blocked : .none }
        if dx <= -threshold { return .next }
        if dx >= threshold { return .previous }
        return .none
    }
}

/// The mini player. Shown by the tab shell only while something is loaded.
struct MiniPlayer: View {
    let tab: AppTab

    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    /// The deck that turns a video track's 60×34 tile into a moving one.
    @Environment(AppModel.self) private var app

    @State private var dragOffset: CGFloat = 0
    /// How far a pull has raised the bar (a rubber band on the finger's travel).
    @State private var lift: CGFloat = 0
    @State private var axis: PlayerDockMotion.MiniAxis?
    @State private var slop: (y: CGFloat, began: Date)?
    /// True while the drag is alive. SwiftUI resets it even when the system cancels the drag and
    /// `onEnded` never runs.
    @GestureState private var dragging = false

    var body: some View {
        if let song = player.currentSong {
            content(song)
        }
    }

    private func content(_ song: Song) -> some View {
        let shape = Capsule(style: .continuous)
        return HStack(spacing: 6) {
            artworkSlot(song)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(song.title)
                        .font(AppTheme.Typeface.title)
                        .lineLimit(1)
                        .accessibilityIdentifier("miniPlayer.title")
                    if song.isExplicit == true {
                        Image(systemName: AppSymbol.explicit).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Text(song.artist)
                    .font(AppTheme.Typeface.bodySmall)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("miniPlayer.artist")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(x: dragOffset * 0.35)

            shuffleButton
            previousButton
            playPauseButton
            Button {
                Haptics.shared.play(.skipNext)
                player.next()
            } label: {
                Image(systemName: AppSymbol.next)
                    .font(.system(size: 19, weight: .semibold))
                    .frame(width: 32, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(player.controlsLocked)
            .opacity(player.controlsLocked ? 0.3 : 1)
            .accessibilityLabel(L10n.widgetNext)
            .accessibilityIdentifier("miniPlayer.next")
            repeatButton
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background {
            if settings.reduceDynamicBlur {
                shape.fill(Color(.secondarySystemBackground))
            } else {
                shape.fill(.regularMaterial)
            }
        }
        .overlay(alignment: .bottom) {
            MiniPlayerProgress()
                .padding(.horizontal, 22)
                .padding(.bottom, 1)
        }
        .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .clipShape(shape)
        .contentShape(shape)
        .onTapGesture {
            // Deliberately silent (Android): the sheet rising is its own confirmation.
            router.nowPlaying.open()
        }
        .gesture(drag)
        .onChange(of: dragging) { _, now in
            guard !now, let cancelled = axis else { return }
            cancelDrag(cancelled)
        }
        .offset(y: -lift)
        .padding(.horizontal, AppTheme.gutter)
        .frame(maxWidth: AppTheme.floatingBarMaxWidth)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPlayer")
        .accessibilityAction(named: Text(L10n.nowPlaying)) { router.nowPlaying.open() }
    }

    /// The tile at the left: square for a song, 16:9 on black for a music video — the shape the
    /// desktop LCD takes when the playing track has video, so the bar does not change size when the
    /// cut switches between audio and video.
    private func artworkSlot(_ song: Song) -> some View {
        let video = song.isVideo
        return ArtworkImage(song: song, pixels: ArtworkSize.row)
            .frame(width: video ? 60 : 40, height: video ? 34 : 40)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                // The live frame sits over the still artwork, as the desktop LCD does: the shape is
                // the same either way, so the bar does not move when the picture arrives or drops.
                if video, app.miniVideoDeck.isShowing {
                    VideoSurface(player: app.miniVideoDeck.player)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .task(id: song.videoId + (router.nowPlaying.coversMiniArt ? "-covered" : "")) {
                // Under the open player the bar's tile is covered, so its 144p deck stands down and
                // the screen's own brings the picture up; uncovering it starts the bar's again.
                await app.miniVideoDeck.track(router.nowPlaying.coversMiniArt ? nil : song, following: player, keepItemWhenHidden: true)
                // A taller rung resolves far slower than the bar's 144p one: fetch it here so the
                // player opens on a picture instead of a black stage.
                await app.videoDeck.prepare(song.isVideo ? song : nil, following: player)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    // Black only once there is a frame to put in it: an awaited 144p stream was
                    // painting the tile black before its first frame, which read as a broken bar.
                    .fill(video && app.miniVideoDeck.isShowing ? Color.black : Color.clear)
            )
            .opacity(router.nowPlaying.coversMiniArt ? 0 : 1)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { rect in
                router.nowPlaying.reportMiniArt(MiniArt(rect: rect, corner: AppTheme.artCorner), on: tab)
            }
            .animation(.easeInOut(duration: 0.3), value: video)
            .accessibilityLabel(song.isVideo ? "Video" : L10n.nowPlaying)
            .accessibilityIdentifier("miniPlayer.artwork")
    }

    /// Shuffle, as the desktop bar carries it: lit while it is on, and its state is never inferred
    /// from the order — the player owns that.
    private var shuffleButton: some View {
        Button {
            Haptics.shared.play(.toggleOn)
            player.toggleShuffle()
        } label: {
            Image(systemName: AppSymbol.shuffle)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(player.shuffleEnabled ? Color.accentColor : Color.primary.opacity(0.55))
                .frame(width: 30, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(player.controlsLocked)
        .opacity(player.controlsLocked ? 0.3 : 1)
        .accessibilityLabel(player.shuffleEnabled ? L10n.shuffleOn : L10n.shuffleOff)
        .accessibilityAddTraits(player.shuffleEnabled ? .isSelected : [])
        .accessibilityIdentifier("miniPlayer.shuffle")
    }

    /// Back, lit only once the track is far enough in to restart, exactly as the player's own row
    /// decides it (`PlayerTransportState.previousEnabled`).
    private var previousButton: some View {
        let enabled = PlayerTransportState.previousEnabled(
            controlsLocked: player.controlsLocked,
            hasPrevious: player.hasPrevious,
            position: player.position
        )
        return Button {
            Haptics.shared.play(.skipPrevious)
            player.previous()
        } label: {
            Image(systemName: AppSymbol.previous)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 32, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.3)
        .accessibilityLabel(L10n.widgetPrevious)
        .accessibilityIdentifier("miniPlayer.previous")
    }

    @ViewBuilder
    private var playPauseButton: some View {
        if player.isBuffering && player.playWhenReady {
            ProgressView()
                .frame(width: 36, height: 40)
                .accessibilityIdentifier("miniPlayer.loading")
        } else {
            Button {
                Haptics.shared.play(player.playWhenReady ? .pause : .resume)
                player.togglePlayPause()
            } label: {
                Image(systemName: player.playWhenReady ? AppSymbol.pause : AppSymbol.play)
                    .font(.system(size: 21, weight: .semibold))
                    .frame(width: 36, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.playWhenReady ? L10n.pause : L10n.play)
            .accessibilityIdentifier("miniPlayer.playPause")
        }
    }

    /// Repeat, the bar's fifth control: off → all → one, drawn as the desktop bar draws it, with
    /// the buzz marking the two edges of the cycle rather than every tap.
    private var repeatButton: some View {
        Button {
            switch player.repeatMode {
            case .off: Haptics.shared.play(.toggleOn)
            case .one: Haptics.shared.play(.toggleOff)
            case .all: Haptics.shared.play(.select)
            }
            player.cycleRepeatMode()
        } label: {
            Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(player.repeatMode == .off ? Color.primary.opacity(0.55) : Color.accentColor)
                .frame(width: 30, height: 40)
                .contentShape(Rectangle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .disabled(player.controlsLocked)
        .opacity(player.controlsLocked ? 0.3 : 1)
        .accessibilityLabel(PlayerRepeatText.label(player.repeatMode))
        .accessibilityAddTraits(player.repeatMode == .off ? [] : .isSelected)
        .accessibilityIdentifier("miniPlayer.repeat")
    }

    /// The finger is read in the window's space because the bar itself moves under it.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { value in
                let dock = router.nowPlaying
                if axis == nil {
                    axis = PlayerDockMotion.miniAxis(value.translation, pullAllowed: dock.allowsPull)
                    slop = (value.translation.height, value.time)
                }
                switch axis {
                case .swipe:
                    dragOffset = value.translation.width
                case .pull:
                    dock.hold(offset: PlayerDockMotion.pullOffset(
                        value.translation.height, from: value.startLocation.y, travel: dock.travel))
                    lift = PlayerDockMotion.pullLift((slop?.y ?? 0) - value.translation.height)
                case .scroll, nil:
                    break
                }
            }
            .onEnded { value in
                defer { axis = nil; slop = nil }
                switch axis {
                case .swipe:
                    withAnimation(.spring(duration: 0.25)) { dragOffset = 0 }
                    perform(MiniPlayerSwipe.action(
                        forTranslation: value.translation.width,
                        verticalTranslation: value.translation.height,
                        locked: player.controlsLocked
                    ))
                case .pull:
                    endPull(value)
                case .scroll, nil:
                    break
                }
            }
    }

    /// The drag died without `onEnded`. A pull raised the cover and nobody released it.
    private func cancelDrag(_ cancelled: PlayerDockMotion.MiniAxis) {
        axis = nil
        slop = nil
        switch cancelled {
        case .pull:
            withAnimation(PlayerDockMotion.liftSpringBack) { lift = 0 }
            router.nowPlaying.abandonHold()
        case .swipe:
            withAnimation(.spring(duration: 0.25)) { dragOffset = 0 }
        case .scroll:
            break
        }
    }

    private func endPull(_ value: DragGesture.Value) {
        let dock = router.nowPlaying
        withAnimation(PlayerDockMotion.liftSpringBack) { lift = 0 }
        guard dock.isPresented else { return }
        let seconds = max(value.time.timeIntervalSince(slop?.began ?? value.time), 0.05)
        let release = PlayerDockMotion.pullRelease(
            offset: dock.travel * (1 - dock.fraction),
            travel: dock.travel,
            releaseVelocity: value.velocity.height,
            averageVelocity: (value.translation.height - (slop?.y ?? 0)) / seconds
        )
        if release.opens {
            dock.open(velocity: release.velocity)
        } else {
            dock.close(velocity: release.velocity)
        }
    }

    private func perform(_ action: MiniPlayerSwipe) {
        Self.perform(action, on: player)
    }

    /// Applies a swipe's outcome to the player (separate so tests can drive it).
    @MainActor
    static func perform(_ action: MiniPlayerSwipe, on player: PlayerController, haptics: Haptics? = nil) {
        let haptics = haptics ?? .shared
        switch action {
        case .next:
            haptics.play(.skipNext)
            player.next()
        case .previous:
            haptics.play(.skipPrevious)
            player.previous()
        case .blocked:
            player.notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: nil)
        case .none:
            break
        }
    }
}

/// The thin progress line along the bottom of the mini player. Its own view so the four-times-a-
/// second position only redraws this, not the bar (PlayerConnection.kt's `PlaybackPosition`).
private struct MiniPlayerProgress: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        let duration = player.duration
        let position = player.position
        let fraction = duration > 0 ? min(max(position / duration, 0), 1) : 0
        GeometryReader { proxy in
            Capsule()
                .fill(Color.primary.opacity(0.55))
                .frame(width: proxy.size.width * fraction, height: 2)
        }
        .frame(height: 2)
        .accessibilityElement()
        .accessibilityIdentifier("miniPlayer.progress")
        .accessibilityLabel(L10n.nowPlaying)
        .accessibilityValue(String(format: "%.1f", position))
    }
}
