import Automix
import BitChordCore
import Downloads
import PlaybackQueue
import SwiftUI

struct SongActionsSheet: View {
    let song: Song
    let model: AppModel

    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    private var store: CollectionsStore {
        CollectionsStore.shared(for: model)
    }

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
            ArtworkImage(url: song.artworkURL(at: 58), pixels: 58, cornerRadius: 10)
                .frame(width: 58, height: 58)

            VStack(alignment: .leading, spacing: 3) {
                Text(song.title)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(2)

                Text(song.artist)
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
            let input = SongMenuModel.input(of: song, model: model, player: player)
            let rows = SongMenuModel.rows(input)

            ForEach(rows, id: \.self) { row in
                rowButton(for: row)
            }

            if song.isVideo {
                actionRow(L10n.convertToVideo, systemImage: "play.rectangle") {
                    Task { await player.switchVersion() }
                    dismiss()
                }
            } else if song.videoId.isEmpty == false {
                actionRow(L10n.convertToAudio, systemImage: "music.note") {
                    Task { await player.switchVersion() }
                    dismiss()
                }
            }
        }
    }

    private func rowButton(for row: SongMenuModel.Row) -> some View {
        Button {
            switch row {
            case .playNext:
                player.playNext(song)
                dismiss()
            case .addToQueue:
                player.addToQueue(song)
                dismiss()
            case .addPlaylist:
                router.present(.addPlaylist(song))
                dismiss()
            case .download:
                model.download(song)
                dismiss()
            case .removeDownload:
                model.removeDownload(song)
                dismiss()
            case .share:
                router.present(.share(song))
                dismiss()
            case .openArtist:
                router.openArtist(song.artist)
                dismiss()
            case .openAlbum:
                if let album = song.album {
                    router.openAlbum(album)
                    dismiss()
                }
            }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: row.systemImage)
                    .font(.system(size: 17))
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                Text(row.title)
                    .font(.system(size: 16))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func actionRow(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 17))
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                Text(title)
                    .font(.system(size: 16))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
