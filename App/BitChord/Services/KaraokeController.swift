//
//  KaraokeController.swift
//  BitChord
//
//  Where karaoke meets playback.
//
//  The separation itself is BitChordKit's, and slow: it decodes a whole track and runs a model over
//  every frame of it. So this owns the *transition*, not the math. While the pass runs the mix keeps
//  playing with the vocal ducked — a karaoke button that silences the song for thirty seconds and
//  then starts it again is worse than no button. When the stem lands, the row is swapped in place
//  at the same millisecond, which is the machinery the version switcher already uses: same queue
//  slot, so nothing is re-queued, nothing jumps, and the position survives.
//

import Automix
import BitChordCore
import Foundation
import Observation
import StreamResolution
import os

@MainActor
@Observable
final class KaraokeController {
    private static let logger = Logger(subsystem: "com.music.bitchord", category: "Karaoke")

    enum Phase: Equatable {
        /// The plain mix is playing with the vocal audible.
        case off
        /// The pass is running; `progress` is 0…1. The mix plays with the vocal ducked.
        case preparing(progress: Double)
        /// The instrumental is playing.
        case on
        case failed(String)
    }

    private(set) var phase: Phase = .off
    /// Which half of the wait the bar is in: the track's audio is still arriving, or the model is
    /// running. Progress alone could not say, so "12%" read as a download of something unknown.
    enum Stage: Equatable { case download, separate }
    private(set) var stage: Stage = .download
    /// The track the instrumental belongs to. Nil whenever ``phase`` is ``off``.
    private(set) var activeVideoId: String?
    /// What went wrong, in the words the error gave: the menu says only "Failed", this is what
    /// the settings page prints so a report can name the step that broke.
    private(set) var failureDetail: String?

    @ObservationIgnored private let separator = KaraokeSeparator()
    @ObservationIgnored private var job: Task<Void, Never>?
    /// The row as it was before the swap, so karaoke can be turned off onto the mix again.
    @ObservationIgnored private var original: Song?
    @ObservationIgnored private weak var player: PlayerController?
    @ObservationIgnored private var resolver: StreamResolver?

    func attach(player: PlayerController, resolver: StreamResolver) {
        self.player = player
        self.resolver = resolver
    }

    /// Whether the song now playing is this controller's instrumental.
    func isActive(_ song: Song?) -> Bool {
        guard let song, let activeVideoId else { return false }
        return song.videoId == activeVideoId && phase == .on
    }

    /// Whether the vocal is being held back right now — the ducked mix before the switch.
    var isDucking: Bool {
        if case .preparing = phase { return true }
        return false
    }

    func toggle() {
        guard let song = player?.currentSong else { return }
        if activeVideoId != nil { stop() } else { start(song) }
    }

    func start(_ song: Song) {
        guard activeVideoId == nil, !song.videoId.isEmpty, let player, let resolver else { return }
        original = song
        activeVideoId = song.videoId
        failureDetail = nil

        if let cached = KaraokeStore.cachedStem(for: song.videoId) {
            swap(to: song, stem: cached, player: player)
            return
        }
        guard AnalyzerModelStore.hasVocalsModel else {
            phase = .failed("The vocal model isn't downloaded. Settings → Analysis models.")
            failureDetail = "No vocals model installed"
            activeVideoId = nil
            return
        }

        phase = .preparing(progress: 0)
        stage = .download
        job = Task { [weak self] in
            guard let self else { return }
            do {
                // The copy is the silent half of the wait, and the longest one: a whole track over
                // the network. It owns the bar's first fifth, the model the rest, so a slow download
                // reads as 12% rather than as a pass that has not started.
                func copy() async throws -> URL {
                    // Audio only, and small: the playback stream of a music video is the picture
                    // and the sound together, tens of megabytes that take longer to arrive and
                    // more chances to expire mid-copy. Karaoke needs the sound, so it asks for the
                    // m4a the downloader would take (128 kbps, a few megabytes a track), which is
                    // also what the desktop's own karaoke fetches.
                    let stream: ResolvedYouTubeStream
                    do {
                        stream = try await resolver.resolveForDownload(song.videoId, maxKbps: 128)
                    } catch {
                        Self.logger.warning("Karaoke: audio-only resolve failed, using playback stream: \(error.localizedDescription, privacy: .public)")
                        stream = try await resolver.resolve(song.videoId)
                    }
                    let headers = await resolver.mediaHeaders(for: stream.url)
                    // The model reads a whole track, so the copy has to be whole: a ranged read
                    // would hand it a fragment and the mask would run out halfway through the song.
                    var fetcher = AutomixRemoteAudioFetcher(headers: headers)
                    // YouTube's fragmented AAC reports twice its real length unless the `moov`
                    // durations are zeroed, which doubled both the decode and the separation — the
                    // long wait, and the tail that had no model output left for it.
                    fetcher.patchHead = { data in _ = YouTubeMP4InitSegment.patchDurations(in: &data) }
                    return try await fetcher.localCopy(of: stream.url) { fraction in
                        Task { @MainActor [weak self] in
                            guard case .preparing = self?.phase else { return }
                            self?.stage = .download
                            self?.phase = .preparing(progress: min(0.2, max(0, fraction) * 0.20))
                        }
                    }
                }
                // A copy that dies on an expiring media URL is asked for once more, freshly
                // resolved: the second request is a different signed URL, not the same failed one.
                var local: URL
                do { local = try await copy() } catch {
                    if error is CancellationError { throw error }
                    Self.logger.warning("Karaoke: retrying the audio copy after \(error.localizedDescription, privacy: .public)")
                    local = try await copy()
                }
                defer { try? FileManager.default.removeItem(at: local) }
                self.stage = .separate

                Self.logger.info("Karaoke: separating \(song.videoId, privacy: .public) from \(local.lastPathComponent, privacy: .public)")
                let stem = try await self.separator.separate(videoId: song.videoId, audio: local) { value in
                    Task { @MainActor [weak self] in
                        guard case .preparing = self?.phase else { return }
                        self?.stage = .separate
                        self?.phase = .preparing(progress: 0.2 + 0.8 * min(1, max(0, value)))
                    }
                }
                try Task.checkCancellation()
                self.swap(to: song, stem: stem, player: player)
            } catch is CancellationError {
                // Turning karaoke off mid-pass is not a failure.
                self.phase = .off
                self.activeVideoId = nil
            } catch {
                Self.logger.error("Karaoke failed: \(error.localizedDescription, privacy: .public)")
                let message = self.explain(error)
                TrackLog.w("Karaoke", "karaoke failed for \(song.videoId): \(message) — \(error.localizedDescription)", about: song.videoId)
                self.phase = .failed(message)
                self.failureDetail = "\(self.stage == .download ? "Downloading the audio" : "Separating"): \(message) — \(error.localizedDescription)"
                // Said once, above the mini player: the menu's row only has room for "Failed".
                player.notice = QueueNotice(message: "Karaoke: \(message)", symbol: nil)
                self.activeVideoId = nil
            }
            self.job = nil
        }
    }

    /// Why the pass stopped, in words a listener can act on: the model missing is a setting, a
    /// copy that never arrived is the network, and a rate or decode refusal is the track itself.
    private func explain(_ error: Error) -> String {
        if let karaoke = error as? KaraokeError {
            switch karaoke {
            case .missingModel:
                return "The vocal model isn't downloaded (Settings → Analysis models)"
            case .undecodable:
                return "The track's audio couldn't be read"
            case .unsupportedSampleRate(let rate):
                return "This track's rate (\(Int(rate)) Hz) isn't one the model runs at"
            case .modelUnavailable:
                return "The vocal model couldn't run on this track"
            case .writeFailed:
                return "The instrumental couldn't be written to disk"
            case .cancelled:
                return "The pass was cancelled"
            }
        }
        if let fetch = error as? AutomixRemoteAudioFetcher.FetchError {
            switch fetch {
            case .httpStatus(let status): return "The audio copy was refused (HTTP \(status))"
            case .empty: return "The audio copy came back empty"
            }
        }
        if error is URLError { return "The audio copy didn't download" }
        return error.localizedDescription
    }

    func stop() {
        job?.cancel()
        job = nil
        let wasPlaying = player?.isPlaying ?? false
        let position = player?.position ?? 0
        if let original, let player, activeVideoId != nil {
            player.swapCurrent(to: original, atMs: Int64(position * 1_000))
            if wasPlaying { player.play() }
        }
        original = nil
        activeVideoId = nil
        phase = .off
        failureDetail = nil
    }

    /// The row with the instrumental behind it. Same `videoId` so the queue slot, the like state
    /// and the artwork all stay put; only the local file changes, which is what
    /// `PlaybackSourceFactory` reads first.
    private func swap(to song: Song, stem: URL, player: PlayerController) {
        var karaoke = song
        karaoke.localPath = stem.path
        karaoke.localUri = stem.absoluteString
        // The instrumental is audio: no video deck, no video-only controls.
        karaoke.isVideo = false
        karaoke.isVideoOrigin = false
        let playing = player.isPlaying
        player.swapCurrent(to: karaoke, atMs: Int64(player.position * 1_000))
        if playing { player.play() }
        phase = .on
        original = song
    }
}
