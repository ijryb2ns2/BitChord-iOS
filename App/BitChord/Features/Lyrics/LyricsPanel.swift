import BitChordCore
import Lyrics
import Playback
import SwiftUI

// LyricsPanel is the shared list and interaction surface for both the portrait and landscape
// players. The chrome is supplied by the host so the same panel can be used in tests and previews.
struct LyricsPanel: View {
    @Environment(\.lyricsPanelChrome) private var chrome
    @Environment(AppSettings.self) private var settings
    @Environment(TranslationController.self) private var translation
    @Environment(LyricsShareController.self) private var share
    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var app

    let lines: [LyricLine]
    let subLines: [LyricLine]?
    let looking: Bool
    let trackKey: String
    let clock: LyricFrameClock
    let isPlaying: Bool
    let onSeek: (Int) -> Void

    var body: some View {
        LyricsPanelContent(
            lines: lines,
            subLines: subLines,
            looking: looking,
            trackKey: trackKey,
            clock: clock,
            isPlaying: isPlaying,
            translation: translation,
            onSeek: onSeek
        )
    }
}

/// The panel proper, fed with plain values so it can be hosted without a player (tests, previews,
/// the debug screens).
struct LyricsPanelContent: View {
    let lines: [LyricLine]
    /// Romanized or translated copies of `lines`, index for index, drawn small under each line.
    let subLines: [LyricLine]?
    /// Whether the lookup for this track is still out.
    let looking: Bool
    let trackKey: String
    let clock: LyricFrameClock
    let isPlaying: Bool
    let translation: LyricsTranslationController
    let onSeek: (Int) -> Void

    @Environment(AppSettings.self) private var settings
    @Environment(\.lyricsPanelChrome) private var chrome
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(LyricsShareController.self) private var share: LyricsShareController?
    @Environment(PlayerController.self) private var player: PlayerController?
    @State private var model = LyricsPanelModel()

    var body: some View {
        let picking = share?.picking ?? false
        ZStack(alignment: .bottom) {
            if lines.isEmpty {
                emptyState
            } else {
                LyricsList(
                    model: model,
                    subLines: subLines,
                    trackKey: trackKey,
                    clock: clock,
                    playing: isPlaying && chrome.active,
                    translation: translation,
                    onSeek: onSeek
                )
            }

            if chrome.active, chrome.controlsOpen, !picking {
                controls
            }
        }
        .onAppear {
            model.autoFollow = chrome.autoFollow
            let panel = model
            clock.onTick = { [weak panel] position in panel?.update(positionMs: position) }
            model.update(positionMs: clock.positionMs)
        }
        .onChange(of: chrome.autoFollow) { _, value in
            model.autoFollow = value
        }
        .onChange(of: lines, initial: true) {
            model.setLines(lines)
            model.update(positionMs: clock.positionMs)
        }
        .onChange(of: trackKey) {
            model.reset()
        }
        .onChange(of: isPlaying) {
            model.update(positionMs: clock.positionMs)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyrics.panel")
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "music.note.list")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text(looking ? L10n.tr("lyrics_loading") : L10n.tr("lyrics_unavailable"))
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            KaraokeTranslationDiscs(
                translation: translation,
                hasLyrics: !lines.isEmpty,
                shown: true,
                translationAllowed: settings.translationEnabled
            )
            .padding(.horizontal, 18)
            .padding(.bottom, 8)
        }
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }
}

private struct LyricsList: View {
    let model: LyricsPanelModel
    let subLines: [LyricLine]?
    let trackKey: String
    let clock: LyricFrameClock
    let playing: Bool
    let translation: LyricsTranslationController
    let onSeek: (Int) -> Void

    @Environment(\.lyricsPanelChrome) private var chrome
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(LyricsShareController.self) private var share
    @Environment(PlayerController.self) private var player
    @State private var viewportHeight: CGFloat = 0
    @State private var visibleRows = Set<Int>()

    var body: some View {
        GeometryReader { proxy in
            ScrollViewReader { scrollProxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(model.lines.enumerated()), id: \.offset) { index, line in
                            LyricsRow(
                                line: line,
                                subLine: subLines?[safe: index],
                                active: model.isActive(index),
                                focused: model.focusLine == index,
                                browsing: model.browsing,
                                translation: translation,
                                reduceMotion: reduceMotion,
                                onTap: { onSeek(index) }
                            )
                            .id(index)
                            .onAppear { visibleRows.insert(index) }
                            .onDisappear { visibleRows.remove(index) }
                        }
                    }
                    .padding(.top, followTop)
                    .padding(.bottom, chrome.listHeight ?? viewportHeight * 0.35)
                }
                .scrollIndicators(.hidden)
                .scrollDisabled(model.browsing && !chrome.controlsOpen)
                .contentMargins(.top, model.isSynced ? followTop : LyricsPanelMetrics.plainTop, for: .scrollContent)
                .onChange(of: model.focusLine, initial: true) { _, focus in
                    guard chrome.active, model.autoFollow, model.isSynced, !model.browsing, !share?.picking ?? false else { return }
                    withAnimation(.easeInOut(duration: 0.28)) {
                        scrollProxy.scrollTo(focus, anchor: .center)
                    }
                }
                .onChange(of: model.browsing) { _, browsing in
                    if !browsing {
                        model.update(positionMs: clock.positionMs)
                    }
                }
                .onChange(of: model.isScrolling) { _, scrolling in
                    chrome.onScrollingChange(scrolling)
                }
                .gesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            guard !chrome.controlsOpen, !model.browsing else { return }
                            if abs(value.translation.height) > 8 {
                                model.browsing = true
                                model.isScrolling = true
                            }
                        }
                        .onEnded { _ in
                            model.isScrolling = false
                        }
                )
            }
            .onAppear { viewportHeight = proxy.size.height }
            .onChange(of: proxy.size.height) { _, height in viewportHeight = height }
        }
    }

    private var followTop: CGFloat {
        LyricsPanelMetrics.followTop(viewport: viewportHeight)
    }

    private var activeOnScreen: Bool {
        visibleRows.contains(model.focusLine)
    }
}

private struct LyricsRow: View {
    let line: LyricLine
    let subLine: LyricLine?
    let active: Bool
    let focused: Bool
    let browsing: Bool
    let translation: LyricsTranslationController
    let reduceMotion: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 5) {
                Text(line.text)
                    .font(.system(size: active ? 22 : 18, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? .white : .white.opacity(0.58))
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let subLine, !subLine.text.isEmpty {
                    Text(subLine.text)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(.white.opacity(active ? 0.68 : 0.38))
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .scaleEffect(active && !reduceMotion ? 1.015 : 1)
        .animation(.easeOut(duration: 0.22), value: active)
    }
}

private struct KaraokeTranslationDiscs: View {
    let translation: LyricsTranslationController
    let hasLyrics: Bool
    let shown: Bool
    let translationAllowed: Bool

    @Environment(AppModel.self) private var app

    private var karaokeApp: AppModel? {
        guard app.settings.karaokeFeature, !app.player.karaokeSafety.tooSlow else { return nil }
        return app
    }

    var body: some View {
        HStack {
            if translationAllowed {
                LyricsTranslationDisc(
                    kind: .romanize,
                    state: translation.romanizationState,
                    showing: translation.showingRomanization,
                    enabled: shown && hasLyrics
                ) { toggle(translation.romanizationState) { translation.toggleRomanization() } }
                if karaokeApp == nil { Spacer() }
                LyricsTranslationDisc(
                    kind: .translate,
                    state: translation.translationState,
                    showing: translation.showingTranslation,
                    enabled: shown && hasLyrics
                ) { toggle(translation.translationState) { translation.toggleTranslation() } }
            }
            if let app = karaokeApp {
                Spacer()
                KaraokeControl(app: app)
            }
        }
        .opacity(shown ? 1 : 0)
        .animation(.easeOut(duration: shown ? 0.22 : 0.16), value: shown)
        .allowsHitTesting(shown)
    }

    private func toggle(_ state: LyricsTranslationState, action: @escaping () -> Void) {
        if case .ready = state { action() }
    }
}

private struct LyricsTranslationDisc: View {
    enum Kind {
        case romanize, translate
    }

    let kind: Kind
    let state: LyricsTranslationState
    let showing: Bool
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(kind == .romanize ? "A" : "文")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(showing ? .black : .white.opacity(0.82))
                .frame(width: 34, height: 34)
                .background {
                    Circle().fill(showing ? .white : .white.opacity(0.16))
                }
                .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(kind == .romanize ? L10n.tr("lyrics_romanize") : L10n.tr("lyrics_translate"))
    }
}

struct LyricsPanelModel {
    var lines: [LyricLine] = []
    var focusLine = 0
    var autoFollow = true
    var isSynced = false
    var browsing = false
    var isScrolling = false
    private var lastPositionMs: Int64 = 0

    mutating func setLines(_ lines: [LyricLine]) {
        self.lines = lines
        focusLine = 0
        isSynced = !lines.isEmpty
    }

    mutating func reset() {
        lines = []
        focusLine = 0
        isSynced = false
        browsing = false
        isScrolling = false
        lastPositionMs = 0
    }

    mutating func update(positionMs: Int64) {
        lastPositionMs = positionMs
        guard !lines.isEmpty else { return }
        var next = 0
        for (index, line) in lines.enumerated() where line.timeMs <= positionMs {
            next = index
        }
        if next != focusLine { focusLine = next }
    }

    func isActive(_ index: Int) -> Bool {
        index == focusLine
    }
}

private enum LyricsPanelMetrics {
    static let plainTop: CGFloat = 24
    static func followTop(viewport: CGFloat) -> CGFloat {
        max(96, viewport * 0.32)
    }
}
