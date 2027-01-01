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
                    playVideo()
                }
            }

            if song.isVideoOrigin {
                actionRow(L10n.convertToAudio, systemImage: "music.note") {
                    playAudio()
                }
            }

            if settings.karaokeFeature {
                actionRow(
                    player.karaoke == nil ? L10n.karaokeStart : L10n.karaokeStop,
                    systemImage: "mic.fill"
                ) {
                    toggleKaraoke()
                }
            }

            if SongMenuModel.nonEmpty(song.artistId) != nil {
                actionRow(L10n.openArtist, systemImage: "person") {
                    openArtist()
                }
            }

            if SongMenuModel.nonEmpty(song.albumId) != nil {
                actionRow(L10n.openAlbum, systemImage: AppSymbol.album) {
                    openAlbum()
                }
            }

            if !song.videoId.isEmpty {
                actionRow(L10n.songInfo, systemImage: "info.circle") {
                    router.present(.songInfo(song))
                    dismiss()
                }

                if let url = DetailText.shareURL(videoId: song.videoId) {
                    ShareLink(item: url, subject: Text(song.title)) {
                        actionRow(L10n.share, systemImage: AppSymbol.share) {}
                    }
                    .buttonStyle(.plain)
                }
            }

            actionRow(L10n.lyricsOffsetThisSong, systemImage: "slider.horizontal.3") {
                router.present(.lyricsOffset)
                dismiss()
            }
        }
    }

    @ViewBuilder
    private func rowButton(for row: SongMenuRow) -> some View {
        switch row {
        case .like(let liked):
            actionRow(
                liked ? L10n.removeFromLiked : L10n.like,
                systemImage: liked ? AppSymbol.heartFilled : AppSymbol.heart
            ) {
                let status = player.likeStatus(of: song)
                let next = player.toggleLike(song)
                Task { await store.ratingChanged(song.videoId, from: status, to: next) }
                dismiss()
            }
        case .dislike(let disliked):
            actionRow(
                disliked ? L10n.undoDislike : L10n.dislike,
                systemImage: disliked ? AppSymbol.dislikeFilled : AppSymbol.dislike
            ) {
                let status = player.likeStatus(of: song)
                let next = player.toggleDislike(song)
                Task { await store.ratingChanged(song.videoId, from: status, to: next) }
                dismiss()
            }
        case .addToPlaylist:
            actionRow(L10n.addToPlaylist, systemImage: AppSymbol.playlistAdd) {
                router.present(.playlistPicker([song]))
                dismiss()
            }
        case .removeFromPlaylist:
            actionRow(L10n.removeFromPlaylist, systemImage: "text.badge.minus") {
                guard let top = router.path(for: router.selectedTab).last,
                      case .playlist(let browseId, _) = top else { return }
                Task { await store.removeFromPlaylist(browseId, song: song) }
                dismiss()
            }
        case .download(let download):
            actionRow(download.label, systemImage: download.symbol) {
                performDownload()
            }
        case .startRadio:
            actionRow(L10n.startRadio, systemImage: AppSymbol.radio) {
                Task { await player.startRadio(from: song) }
                dismiss()
            }
        case .playNext:
            actionRow(L10n.playNext, systemImage: AppSymbol.playNext) {
                _ = player.playNext([song])
                dismiss()
            }
        case .addToQueue:
            actionRow(L10n.addToQueue, systemImage: AppSymbol.addToQueue) {
                _ = player.addToQueue([song])
                dismiss()
            }
        case .openAlbum:
            openAlbumRow()
        case .openArtist:
            openArtistRow()
        case .songInfo:
            actionRow(L10n.songInfo, systemImage: "info.circle") {
                router.present(.songInfo(song))
                dismiss()
            }
        case .share:
            if let url = DetailText.shareURL(videoId: song.videoId) {
                ShareLink(item: url, subject: Text(song.title)) {
                    actionRow(L10n.share, systemImage: AppSymbol.share) {}
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func openAlbumRow() -> some View {
        actionRow(L10n.openAlbum, systemImage: AppSymbol.album) {
            openAlbum()
        }
    }

    private func openArtistRow() -> some View {
        actionRow(L10n.openArtist, systemImage: "person") {
            openArtist()
        }
    }

    private func actionRow(
        _ title: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.primary)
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
        .overlay(alignment: .bottom) {
            Divider().opacity(0.25)
        }
    }

    private func playVideo() {
        let source = QueueSource.inferred(from: song, queueLabel: L10n.queue)
        _ = player.playSong(song, source: source)
        router.nowPlaying.open()
        dismiss()
    }

    private func playAudio() {
        let source = QueueSource.inferred(from: song, queueLabel: L10n.queue)
        _ = player.playSong(song, source: source)
        Task { await player.switchVersion(automatic: true) }
        router.nowPlaying.open()
        dismiss()
    }

    private func toggleKaraoke() {
        if let session = player.karaoke {
            session.stop()
            dismiss()
            return
        }

        if let reason = player.karaokeSafety.startFailure {
            player.notice = QueueNotice(message: L10n.tr(reason), symbol: "mic.slash")
            dismiss()
            return
        }

        guard model.karaokeModel.isInstalled else {
            player.notice = QueueNotice(
                message: L10n.karaokeDownloadFailed,
                symbol: "mic.slash"
            )
            dismiss()
            return
        }

        var mix = KaraokeMix()
        mix.vocals = settings.karaokeVocals
        mix.drums = settings.karaokeDrums
        mix.bass = settings.karaokeBass
        mix.instruments = settings.karaokeInstruments

        if !model.startKaraoke(mix: mix) {
            player.notice = QueueNotice(
                message: L10n.karaokeNotOnOutput,
                symbol: "mic.slash"
            )
        }
        dismiss()
    }

    private func openArtist() {
        guard let artistId = SongMenuModel.nonEmpty(song.artistId) else { return }
        router.open(.artist(
            browseId: artistId,
            seed: BrowseItem(
                browseId: artistId,
                title: song.artist,
                subtitle: L10n.artist,
                thumbnailUrl: nil,
                type: .artist
            )
        ))
        dismiss()
    }

    private func openAlbum() {
        guard let albumId = SongMenuModel.nonEmpty(song.albumId) else { return }
        router.open(.album(
            browseId: albumId,
            seed: BrowseItem(
                browseId: albumId,
                title: song.albumName ?? song.title,
                subtitle: song.artist,
                thumbnailUrl: song.thumbnailUrl,
                type: .album
            )
        ))
        dismiss()
    }

    private func performDownload() {
        let service = store.service
        switch service.downloadState(song.videoId) {
        case .queued, .running:
            service.cancelDownload(song.videoId)
        case .failed:
            store.download(song)
        case nil:
            if service.isDownloaded(song.videoId) {
                service.deleteDownload(song.videoId)
            } else {
                store.download(song)
            }
        }
        dismiss()
    }
}
