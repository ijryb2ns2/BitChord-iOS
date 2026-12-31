// Lyrics microphone and live four-part mixer for the active playback session.
import Automix
import BitChordCore
import SwiftUI

struct KaraokeControl: View {
    let app: AppModel
    @Environment(\.lyricsPanelChrome) private var chrome
    @State private var confirming = false

    var body: some View {
        let active = app.player.karaoke != nil
        Button {
            chrome.onKaraokeInteraction(false)
            if let session = app.player.karaoke {
                session.stop()
            } else if app.settings.preferMusicOnly {
                explain("karaoke_pure")
            } else if app.player.isInParty {
                explain("karaoke_party")
            } else if let reason = app.player.karaokeSafety.startFailure {
                explain(reason)
            } else if app.karaokeModel.isInstalled {
                start()
            } else {
                confirming = true
            }
        } label: {
            Image(systemName: "mic.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(active ? .black : .white.opacity(0.85))
                .frame(width: 34, height: 34)
                .background {
                    if active {
                        Circle().fill(.white)
                    } else {
                        Circle().fill(.white.opacity(0.18))
                    }
                }
                .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.tr(active ? "karaoke_stop" : "karaoke_start"))
        .accessibilityIdentifier("lyrics.karaoke")
        .alert(L10n.tr("karaoke_download"), isPresented: $confirming) {
            Button(L10n.cancel, role: .cancel) {}
            Button(L10n.tr("karaoke_confirm")) { start() }
        } message: {
            Text(L10n.tr("karaoke_explain"))
        }
        .onChange(of: confirming) { _, open in chrome.onKaraokeInteraction(open) }
        .onDisappear { chrome.onKaraokeInteraction(false) }
    }

    private func start() {
        guard app.settings.karaokeFeature else { return }
        if let reason = app.player.karaokeSafety.startFailure { return explain(reason) }
        var mix = KaraokeMix()
        mix.vocals = app.settings.karaokeVocals
        mix.drums = app.settings.karaokeDrums
        mix.bass = app.settings.karaokeBass
        mix.instruments = app.settings.karaokeInstruments
        if !app.startKaraoke(mix: mix) { explain("karaoke_not_on_output") }
    }

    private func explain(_ key: String) {
        app.player.notice = QueueNotice(message: L10n.tr(key), symbol: "mic.slash")
    }
}

struct KaraokeLevels: View {
    let session: KaraokePlayback
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(spacing: 10) {
            row("vocals", "person.wave.2", \.vocals)
            row("drums", "circle.grid.3x3.fill", \.drums)
            row("bass", "waveform", \.bass)
            row("instruments", "guitar", \.instruments)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
    }

    private func row(_ name: String, _ symbol: String, _ keyPath: WritableKeyPath<KaraokeMix, Float>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(L10n.tr("karaoke_\(name)"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
            Slider(value: Binding(
                get: { session.mix[keyPath: keyPath] },
                set: { session.mix[keyPath: keyPath] = $0 }
            ), in: 0...1)
            .tint(.white)
            .frame(width: 120)
        }
    }
}
