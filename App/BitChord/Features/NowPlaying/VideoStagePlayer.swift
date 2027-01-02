import AVFoundation
import BitChordCore
import SwiftUI

/// A video track in a landscape window, drawn the way the PC player draws it: the picture keeps the
/// stage and the panel takes a column beside it, instead of the panel replacing the picture.
///
/// The three states are the same stage with a different column: the lyrics take about a fifth of the
/// window, the queue about half, and with neither the picture has the whole width. The quality chip
/// stays in the corner in all three, because the reason to change the rung (a metered connection, a
/// picture that stutters) does not depend on which panel is up. The stage itself fills the window
/// under the system bars (insets pad only the chrome), so the picture and the frosted lyrics column
/// reach every edge.
struct VideoStagePlayer: View {
    let song: Song
    let model: NowPlayingModel
    /// The whole window: the stage runs edge to edge under the system bars, and the safe-area
    /// insets come in as numbers so the chrome can stay clear of the notch and home indicator.
    /// Padding the whole stage by them instead left the picture and the frosted lyrics column
    /// ending at the safe-area edge, with a black band under them and the words cut short of
    /// the bottom of the screen.
    let size: CGSize
    var insets = EdgeInsets()

    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings

    /// The video alone, chrome and column away. Toggled by the corner button, the way the PC's
    /// expand control behaves; any tap brings it back.
    @State private var immersive = false

    private var pane: PlayerPane { model.panes.pane }
    /// What the picture is given. Every control is laid out inside this, so opening a panel moves
    /// the transport and its buttons left with the picture instead of drawing them over the words.
    private var pictureWidth: CGFloat { max(0, size.width - panelWidth) }
    /// Lyrics over a playing picture: the video runs edge to edge behind the words, which sit on a
    /// frosted panel rather than in a column that pushed the picture aside (the PC's own layout).
    private var lyricsOverVideo: Bool { pane == .lyrics && app.videoDeck.showsFrames }
    private var gutter: CGFloat { compact ? 24 : 40 }
    /// The PC keeps the deck to a column rather than running it from edge to edge: the scrubber
    /// spans a little under half a thousand points, so the title and the two buttons sit over it
    /// and the transport stays under its middle.
    private var controlsWidth: CGFloat { min(620, max(0, pictureWidth - gutter * 2)) }
    private var compact: Bool { size.height < NowPlayingLayout.landscapeCompactHeight }
    /// The first source the listener kept on their list: the name the capsule carries, as the
    /// PC's `lrc.red ▾` names the one the lines came from.
    private var currentLyricSource: LyricsSource? {
        LyricsSource.ordered(settings.lyricsSourceOrder).first { settings.lyricsSources.contains($0) }
    }

    /// The column the panel takes. The PC gives the lyrics roughly a fifth of the window and the
    /// queue half of it, and keeps what is left to the picture.
    private var panelWidth: CGFloat {
        guard !immersive else { return 0 }
        switch pane {
        case .main: return 0
        case .lyrics: return min(440, max(320, size.width * 0.22))
        case .queue: return min(size.width * 0.52, 720)
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            PlayerArtworkBlurBackdrop(url: PlayerArtworkLoader.url(for: song), palettes: app.palettes)
                .ignoresSafeArea()
                .opacity(pane == .queue || !app.videoDeck.showsFrames ? 1 : 0)
            // The picture itself, full bleed, behind whatever column the lyrics take: cropping it
            // to the left of the panel is what left the black band at the bottom of the window.
            if lyricsOverVideo {
                StagePicture(player: app.videoDeck.player, fill: true)
                    .ignoresSafeArea()
            }
            HStack(spacing: 0) {
                pictureColumn
                    .frame(width: max(0, size.width - panelWidth))
                panelColumn
                    .frame(width: panelWidth)
                    .background {
                        if lyricsOverVideo {
                            Rectangle()
                                .fill(.ultraThinMaterial)
                                .ignoresSafeArea()
                        }
                    }
                    .clipped()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .gesture(
            DragGesture(minimumDistance: 20, coordinateSpace: .global)
                .onEnded { value in
                    if value.translation.height > 120, abs(value.translation.width) < value.translation.height {
                        router.nowPlaying.close(velocity: value.velocity.height)
                    }
                }
        )
    }

    // MARK: - Picture

    private var pictureColumn: some View {
        // The queue state draws the picture as the release card it is: rounded, inset, standing on
        // the backdrop, with the list beside it taking the rest. Lyrics over the picture draw
        // nothing here: that picture is the full-bleed layer underneath.
        Group {
            if lyricsOverVideo {
                Color.clear
            } else {
                StagePicture(player: app.videoDeck.player, inset: pane == .queue ? 26 : 0,
                             rounded: pane == .queue,
                             fill: pane != .queue && app.videoDeck.showsFrames,
                             waiting: pane != .queue && !app.videoDeck.showsFrames)
            }
        }
            .overlay {
                // Only the bare picture takes the tap that brings the chrome back: as an overlay
                // between the picture and its controls, it never sits in front of a button.
                if immersive {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { immersive = false } }
                }
            }
            .overlay {
                // Why there is no picture, on the stage itself: a stream that is still opening, or
                // the error it ended with, instead of a black rectangle that says nothing.
                if pane != .queue, let note = app.videoDeck.stageNote {
                    Text(note)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.black.opacity(0.5)))
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .top) {
                if !immersive { chrome }
            }
            .overlay(alignment: .bottom) {
                if !immersive {
                    VStack(spacing: compact ? 6 : 10) {
                        if pane != .queue {
                            controls
                                .frame(width: controlsWidth)
                        }
                        // The two corners the PC keeps in every state: the lyrics on the left,
                        // the sound and the queue on the right.
                        HStack(spacing: 22) {
                            Button {
                                withAnimation(NowPlayingMotion.collapse) { model.panes.toggleLyrics() }
                            } label: {
                                Image(systemName: AppSymbol.lyrics)
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(model.panes.lyricsOpen ? Color.accentColor : .white)
                                    .frame(width: 40, height: 40)
                                    .background(Circle().fill(Color.white.opacity(0.14)))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(model.panes.lyricsOpen ? L10n.closeLyrics : L10n.openLyrics)
                            Spacer(minLength: 0)
                            Button { model.sheet = .output } label: {
                                Image(systemName: "speaker.wave.2.fill")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 40, height: 40)
                                    .background(Circle().fill(Color.white.opacity(0.14)))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.upNext)
                            Button {
                                withAnimation(NowPlayingMotion.collapse) { model.panes.toggleQueue() }
                            } label: {
                                Image(systemName: AppSymbol.queue)
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(model.panes.queueOpen ? Color.accentColor : .white)
                                    .frame(width: 40, height: 40)
                                    .background(Circle().fill(Color.white.opacity(0.14)))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.upNext)
                            .accessibilityIdentifier("nowPlaying.queue")
                        }
                        .padding(.leading, gutter + insets.leading)
                        .padding(.trailing, gutter + insets.trailing)
                        .padding(.bottom, insets.bottom + (compact ? 8 : 14))
                    }
                }
            }
            .accessibilityIdentifier("nowPlaying.videoStage")
    }

    // MARK: - Panel

    @ViewBuilder
    private var panelColumn: some View {
        switch pane {
        case .main:
            Color.clear
        case .lyrics:
            VStack(spacing: 0) {
                lyricsBar
                    .padding(.horizontal, compact ? 16 : 22)
                    .padding(.bottom, 6)
                LyricsPanel()
                    .padding(.horizontal, compact ? 18 : 26)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            .padding(.top, insets.top + (compact ? 8 : 14))
            .frame(maxHeight: .infinity, alignment: .top)
            .transition(.opacity)
        case .queue:
            QueuePanel()
                .padding(.horizontal, compact ? 18 : 28)
                .padding(.top, insets.top + (compact ? 8 : 18))
                .transition(.opacity)
        }
    }

    // MARK: - Lyrics bar

    /// The PC's capsule over the words: which source the lines came from, karaoke, and the offset
    /// that lines them up. Each one is the sheet the player already has, so the column carries the
    /// same three ways to fix a wrong lyric as the song's own menu does.
    private var lyricsBar: some View {
        HStack(spacing: 0) {
            Button { router.present(.lyricsSources) } label: {
                HStack(spacing: 6) {
                    Text(currentLyricSource?.label ?? L10n.lyricsSources)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.lyricsSources)
            Button { app.karaoke.toggle() } label: {
                Image(systemName: app.karaoke.phase == .on ? "mic.slash" : "mic")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(app.karaoke.phase == .on ? Color.accentColor : .white)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Karaoke")
            .accessibilityIdentifier("lyrics.karaoke")
            Button { router.present(.lyricsOffset) } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.lyricsOffset)
            .accessibilityIdentifier("lyrics.offset")
        }
        .padding(.horizontal, 4)
        .frame(height: 36)
        .background(Capsule().fill(Color.white.opacity(0.12)))
        .frame(maxWidth: .infinity, alignment: .center)
    }

    // MARK: - Chrome

    private var chrome: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.white.opacity(0.55))
                .frame(width: 44, height: 4)
                .padding(.top, 6)
            HStack(alignment: .top) {
                Button {
                    router.nowPlaying.close()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, (compact ? 14 : 24) + insets.leading)
                .accessibilityLabel(L10n.close)
                .accessibilityIdentifier("nowPlaying.close")

                Spacer(minLength: 0)

                if !immersive {
                    QualityChip(deck: app.videoDeck, song: song, player: player)
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { immersive = true }
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(Color.black.opacity(0.45)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Full screen")
                }
            }
            .padding(.top, insets.top + (compact ? 8 : 16))
            .padding(.trailing, (compact ? 14 : 24) + insets.trailing)
            Spacer(minLength: 0)
        }
        .opacity(immersive ? 0.0 : 1.0)
    }

    /// The deck over the picture, as the PC lays it out: who is singing and the two buttons on the
    /// left of the scrubber, then shuffle/transport/repeat as one centred group under it.
    private var controls: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(song.title)
                            .font(.system(size: compact ? 16 : 20, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if song.isExplicit == true {
                            Image(systemName: AppSymbol.explicit)
                                .font(.system(size: compact ? 10 : 11))
                                .foregroundStyle(.white.opacity(0.8))
                                .accessibilityHidden(true)
                        }
                    }
                    if !song.artist.isEmpty {
                        Text(song.creditLine)
                            .font(.system(size: compact ? 12 : 14))
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: compact ? 10 : 14) {
                    Button {
                        _ = player.toggleLike(song)
                    } label: {
                        Image(systemName: player.likeStatus(of: song) == .like ? "star.fill" : "star")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.like)
                    .accessibilityIdentifier("nowPlaying.stageLike")
                    Button {
                        model.sheet = .songActions
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.more)
                    .accessibilityIdentifier("nowPlaying.stageMore")
                }
                .padding(.bottom, 2)
            }
            PlayerScrubberView(scrub: model.scrub, loading: player.isSwappingVersion,
                               badge: PlayerQuality.badge(player: player, app: app),
                               thin: true)
            HStack(spacing: compact ? 30 : 44) {
                Button { player.toggleShuffle() } label: {
                    Image(systemName: "shuffle")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(player.shuffleEnabled ? Color.accentColor : .white.opacity(0.7))
                }
                .buttonStyle(.plain)
                PlayerTransport(compact: compact)
                Button { player.cycleRepeatMode() } label: {
                    Image(systemName: "repeat")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(player.repeatMode == .off ? .white.opacity(0.7) : Color.accentColor)
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, compact ? 6 : 8)
    }
}

/// The picture, fitted to a 16:9 frame inside whatever the column offers: black bars above and below
/// rather than a crop, as the PC's deck letterboxes.
private struct StagePicture: View {
    let player: AVPlayer
    var inset: CGFloat = 0
    var rounded = false
    /// The wide stage has the picture for itself, so it fills the window instead of standing
    /// letterboxed between two black bars; the queue state keeps the release card.
    var fill = false
    /// No picture yet: the stage keeps its place and lets the artwork behind show through, rather
    /// than opening on a black rectangle for the second or two the stream takes.
    var waiting = false

    var body: some View {
        GeometryReader { geo in
            let frame = Self.frame(in: CGSize(width: max(0, geo.size.width - inset * 2),
                                              height: max(0, geo.size.height - inset * 2)))
            if waiting {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if fill {
                ZStack {
                    Color.black
                    VideoSurface(player: player, fill: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            } else if rounded {
                VideoSurface(player: player)
                    .frame(width: frame.width, height: frame.height)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.4), radius: 18, y: 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ZStack {
                    Color.black
                    VideoSurface(player: player)
                        .frame(width: frame.width, height: frame.height)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// A 16:9 box inside `box`, letterboxed on whichever axis is short.
    static func frame(in box: CGSize) -> CGSize {
        guard box.width > 0, box.height > 0 else { return .zero }
        let ratio: CGFloat = 16.0 / 9.0
        if box.width / box.height > ratio {
            return CGSize(width: box.height * ratio, height: box.height)
        }
        return CGSize(width: box.width, height: box.width / ratio)
    }
}

/// The rung the picture is drawn at, in the corner of the stage. The cap is what the deck asks
/// YouTube for, so a change reloads the stream at the new height.
private struct QualityChip: View {
    let deck: VideoDeck
    let song: Song
    let player: PlayerController

    private static let rungs = [1080, 720, 480, 360, 240, 144]

    var body: some View {
        Menu {
            // 1440p and 4K exist on YouTube as VP9/AV1, which AVPlayer cannot decode; saying so
            // beats a rung that quietly lands on the same 1080 picture.
            Button {} label: {
                Label("1440p / 4K needs a decoder iOS lacks", systemImage: "info.circle")
            }
            .disabled(true)
            Divider()
            ForEach(Self.rungs, id: \.self) { height in
                Button {
                    Task { @MainActor in await deck.changeQuality(to: height, song: song, following: player) }
                } label: {
                    if deck.maxHeight == height {
                        Label(name(height), systemImage: "checkmark")
                    } else {
                        Text(name(height))
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(deck.isShowing ? name(deck.videoHeight ?? deck.maxHeight) : "Quality")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(Capsule().fill(Color.black.opacity(0.45)))
        }
        .accessibilityIdentifier("nowPlaying.quality")
    }

    private func name(_ height: Int) -> String {
        switch height {
        case 1080: return "FullHD"
        case 720: return "HD"
        default: return "\(height)p"
        }
    }
}
