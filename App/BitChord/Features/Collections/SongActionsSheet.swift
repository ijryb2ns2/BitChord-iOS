import Automix
import BitChordCore
import Downloads
import SwiftUI

struct SongActionsSheet: View {
    let song: Song
    let model: AppModel
    @Environment(PlaybackQueue.self) private var queue
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(ToastCenter.self) private var toast
    @Environment(NavigationRouter.self) private var router
    @Environment(SheetDismissal.self) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                header
                actions
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 28)
        }
        .scrollIndicators(.hidden)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(.ultraThinMaterial)
    }

    private var header: some View {
        HStack(spacing: 14) {
            ArtworkImage(url: song.artworkURL, size: 58, cornerRadius: 10)
                .frame(width: 58, height: 58)
            VStack(alignment: .leading, spacing: 3) {
                Text(song.title)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(2)
                Text(song.artistNames)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 14)
    }

    private var actions: some View {
        VStack(spacing: 0) {
            actionRow("play_next", systemImage: "text.badge.plus") {
                queue.addNext(song)
                toast.show(L10n.tr("added_next"))
                dismiss()
            }
            actionRow("add_to_queue", systemImage: "list.bullet") {
                queue.append(song)
                toast.show(L10n.tr("added_queue"))
                dismiss()
            }
            if song.isVideo {
                actionRow("play_video", systemImage: "play.rectangle") {
                    player.playVideo(song)
                    dismiss()
                }
            }
            if song.isVideoOrigin {
                actionRow("play_audio", systemImage: "music.note") {
                    player.playAudio(song)
                    dismiss()
                }
            }
            if settings.karaokeFeature, player.karaoke == nil {
                actionRow("karaoke_start", systemImage: "mic.fill") {
                    startKaraoke()
                    dismiss()
                }
            }
            actionRow("add_to_playlist", systemImage: "plus.square.on.square") {
                router.openAddToPlaylist(song)
                dismiss()
            }
            actionRow("view_artist", systemImage: "person.crop.circle") {
                if let artist = song.artists.first {
                    router.openArtist(artist)
                    dismiss()
                }
            }
            if let album = song.album {
                actionRow("view_album", systemImage: "square.stack") {
                    router.openAlbum(album)
                    dismiss()
                }
            }
            if let url = song.sourceURL {
                actionRow("open_source", systemImage: "safari") {
                    router.openURL(url)
                    dismiss()
                }
            }
            actionRow("copy_link", systemImage: "link") {
                if let url = song.sourceURL {
                    UIPasteboard.general.url = url
                    toast.show(L10n.tr("link_copied"))
                }
                dismiss()
            }
        }
    }

    private func actionRow(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 24)
                Text(L10n.tr(title))
                    .font(.system(size: 16))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.25)
        }
    }

    private func startKaraoke() {
        var mix = KaraokeMix()
        mix.vocals = model.settings.karaokeVocals
        mix.drums = model.settings.karaokeDrums
        mix.bass = model.settings.karaokeBass
        mix.instruments = model.settings.karaokeInstruments
        _ = model.startKaraoke(mix: mix)
    }
}
