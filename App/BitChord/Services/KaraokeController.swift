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
                    // The model reads a whole track, so the copy has to be whole. It is fetched the
                    // way the desktop's karaoke fetches it (`fetchTrackAudio`), in pieces: one long
                    // GET for the whole track was dying part way through, which is the download that
                    // showed a little progress and then failed.
                    return try await Self.downloadInPieces(stream, headers: headers) { fraction in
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

    // MARK: - The audio copy

    /// Downloads `stream` in HTTP Range pieces and returns a local `.m4a` holding the whole track.
    ///
    /// googlevideo lets a long single GET die part way through — the body simply stops, or the
    /// connection errors out — so a whole-track request failed at some byte and the pass never
    /// reached the model (the bar showed a little progress and then "Failed"). Each piece is asked
    /// for on its own with `Range: bytes=a-b`, sized to what the client that minted the URL serves
    /// reliably (``StreamResolver/rangeBytes(for:)`` — a mebibyte, or half that for the narrow
    /// clients), and a piece that fails on transport or a 5xx is retried. A 403/410/404/416 means
    /// the signed URL itself is no longer honoured; that is thrown at once so `start`'s retry can
    /// resolve a fresh one. YouTube's fragmented AAC reports twice its real length unless the
    /// `moov` durations are zeroed, so the opening is patched exactly as the analysis copy was.
    private static func downloadInPieces(
        _ stream: ResolvedYouTubeStream,
        headers: [String: String],
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let url = stream.url
        let piece = max(64 * 1024, StreamResolver.rangeBytes(for: url))
        let directory = FileManager.default.temporaryDirectory
        let temporary = directory.appendingPathComponent("karaoke-download-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else {
            throw AutomixRemoteAudioFetcher.FetchError.empty
        }
        let handle = try FileHandle(forWritingTo: temporary)
        var total = max(0, stream.contentLength ?? 0)
        var written: Int64 = 0
        let retries = 3
        do {
            var pieces = 0
            while pieces < 8_192 {
                try Task.checkCancellation()
                if total > 0, written >= total { break }
                let from = written
                let end = total > 0 ? min(total, from + piece) - 1 : from + piece - 1
                var request = URLRequest(url: url)
                for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
                request.setValue("bytes=\(from)-\(end)", forHTTPHeaderField: "Range")
                var attempt = 0
                var received: Data?
                var response: URLResponse?
                while attempt < retries {
                    attempt += 1
                    do {
                        let (data, answer) = try await BitChordHTTP.session.data(for: request)
                        if let http = answer as? HTTPURLResponse {
                            let code = http.statusCode
                            if (200..<300).contains(code) {
                                received = data
                                response = answer
                                break
                            }
                            if code == 416, written > 0 {
                                // Asked past the end: everything up to `written` is already here.
                                received = Data()
                                response = answer
                                break
                            }
                            if code == 403 || code == 410 || code == 404 || code == 416 {
                                throw AutomixRemoteAudioFetcher.FetchError.httpStatus(code)
                            }
                            if attempt >= retries { throw AutomixRemoteAudioFetcher.FetchError.httpStatus(code) }
                        } else {
                            received = data
                            response = answer
                            break
                        }
                    } catch let error as AutomixRemoteAudioFetcher.FetchError {
                        throw error
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        if Task.isCancelled { throw CancellationError() }
                        if attempt >= retries { throw error }
                    }
                    try? await Task.sleep(for: .milliseconds(300 * attempt))
                    try Task.checkCancellation()
                }
                guard let data = received, let answer = response else {
                    throw AutomixRemoteAudioFetcher.FetchError.empty
                }
                let status = (answer as? HTTPURLResponse)?.statusCode ?? 206
                if status == 416, written > 0 { break }
                if total == 0, let http = answer as? HTTPURLResponse {
                    total = Self.totalLength(of: http) ?? (status == 200 ? Int64(data.count) : 0)
                }
                if status == 200, written > 0 {
                    // The server answered the whole file from the start instead of the piece asked
                    // for: what was written is the same opening, so start over with this one.
                    try handle.truncate(atOffset: 0)
                    written = 0
                }
                guard !data.isEmpty else { throw AutomixRemoteAudioFetcher.FetchError.empty }
                try handle.write(contentsOf: data)
                written += Int64(data.count)
                pieces += 1
                if total == 0, status == 200 { total = written }
                if total == 0, Int64(data.count) < end - from + 1 { total = written }
                if total > 0 { progress(min(1, Double(written) / Double(total))) }
                if total > 0, written >= total { break }
            }
            try Task.checkCancellation()
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        let fileExtension = url.pathExtension.isEmpty ? "m4a" : url.pathExtension
        let destination = directory.appendingPathComponent("karaoke-audio-\(UUID().uuidString).\(fileExtension)")
        do {
            try FileManager.default.moveItem(at: temporary, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else {
            try? FileManager.default.removeItem(at: destination)
            throw AutomixRemoteAudioFetcher.FetchError.empty
        }
        Self.patchDurations(of: destination)
        return destination
    }

    /// Zeroes the `moov` durations of YouTube's fragmented AAC in place (the first mebibyte holds
    /// the whole `moov`). Best effort: an unpatched copy still decodes, only slower.
    private static func patchDurations(of file: URL) {
        guard let handle = try? FileHandle(forUpdating: file) else { return }
        defer { try? handle.close() }
        guard let original = try? handle.read(upToCount: 1_024 * 1_024), !original.isEmpty else { return }
        var patched = original
        _ = YouTubeMP4InitSegment.patchDurations(in: &patched)
        guard patched != original, patched.count == original.count else { return }
        try? handle.seek(toOffset: 0)
        try? handle.write(contentsOf: patched)
    }

    /// The whole size stated by a `Content-Range: bytes a-b/total` header.
    private static func totalLength(of response: HTTPURLResponse) -> Int64? {
        guard let header = response.value(forHTTPHeaderField: "Content-Range"),
              let slash = header.lastIndex(of: "/") else { return nil }
        return Int64(header[header.index(after: slash)...].trimmingCharacters(in: .whitespaces))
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
