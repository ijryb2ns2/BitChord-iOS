import BitChordCore
import Foundation
import os

/// Where the player gets its lyrics.
///
/// The sources (`LyricsSource`), tried in the user's priority order; a hidden one is never
/// asked, whatever the saved settings say:
///  - lrc.red, Apple Music TTML filed by ISRC and the catalogue BiniLyrics itself answers from.
///  - BiniLyrics and BetterLyrics — Apple Music TTML, per-syllable, from
///    independent hosts so one having a bad day doesn't cost the timing.
///  - LyricsPlus — the YouLy+ backend; finest timing of the lot, flakiest hosting.
///  - Unison — contributed rather than licensed; thin, occasionally the only place a track exists.
///  - LRCLIB, KuGou — line-synced, but between them almost always up.
///  - YouTube captions and the YouTube Music Lyrics tab — keyed on the playing video.
///  - Genius — plain text, last resort.
///
/// Every enabled source is asked *at the same time*, and the first usable answer is shown
/// without waiting for the ones ahead of it to finish: after one is in hand the lookup waits a
/// short, rank-dependent grace — about a second — for a higher-priority source that is merely
/// a little slower, and no longer at all once that source is known to be a miss. Priority still
/// decides who wins a tie, so a fast top source is unaffected; what stops happening is a top
/// host timing out for six seconds while three databases behind it already had the words.
/// Asked one after another instead, a miss on each source would cost its own round trip before
/// the next was even tried.
///
/// A word-timed answer wins outright. Failing that, a line-timed one is taken from the
/// highest-priority source that had it — better a whole line lighting up in sync than the
/// right animation on lyrics that don't exist.
///
/// ### Matching on the recording
///
/// Everything above matches a *name*, and a name is ambiguous in a way that matters: a
/// single and its album cut share a title, an artist and very nearly a length, and
/// routinely differ in the words. An ISRC names one recording and settles it. lrc.red,
/// BiniLyrics and LyricsPlus accept one, and BiniLyrics is also the one that hands them out.
///
/// So the recording is settled *before* anybody is asked for words: one small search
/// against BiniLyrics, capped at `identifyTimeout` and remembered against the video id and the
/// length it was matched at — a track asked about twice pays for this once, and a copy of
/// another length is identified for that length. A downloaded or local file can skip it: its
/// own tags name the recording (`LyricsTrack.isrc`).
///
/// Only run when BiniLyrics is enabled. A source somebody has turned off is a source this
/// app does not contact — not even for something it would only use to help the others.
public final class LyricsRepository: Sendable {
    /// A repository on the app's HTTP stack (``BitChordHTTP``) with every built-in provider.
    public static let shared = LyricsRepository()

    /// Longest the lookup will wait to find out which recording this is. Short on purpose:
    /// knowing the recording makes every match better, but not knowing it only puts things
    /// back where they were a release ago, and a lyrics panel sitting empty because one host
    /// is having a slow morning is a worse failure than a fuzzy match.
    static let identifyTimeout: TimeInterval = 1.5

    /// Ceiling on a lookup where nothing has answered at all: after this the panel says it has no
    /// lyrics rather than leaving the spinner up for sources that are each timing out separately.
    static let lookupCeiling: TimeInterval = 8

    /// Ceiling on one source's whole attempt. Providers bound each request themselves; this bounds
    /// the ones that make several, so a host that answers slowly can't hold the panel indefinitely.
    static let sourceDeadline: TimeInterval = 10

    /// The sources that can match on an ISRC, and so wait for one before starting.
    static let isrcSources: Set<LyricsSource> = [.biniLyrics, .betterLyrics, .betterLyricsPortato]

    /// How long a chosen answer waits for a higher-priority one that is still in flight, by how
    /// good the chosen answer already is. Word timings need almost nothing — only another catalogued
    /// recording would do better — while a plain answer is worth spending a moment on in case a
    /// timed one is a beat behind. With syllable priority on, a merely line-timed answer is a fallback
    /// the listener asked us to look past, so it waits appreciably longer for a word-timed one.
    static func patience(rank: Int, prioritizeSyllableSync: Bool) -> TimeInterval {
        switch rank {
        case 3: return 0.5
        case 2: return prioritizeSyllableSync ? 3.0 : 0.7
        case 1: return 0.8
        default: return 1.2
        }
    }

    /// How good an answer is: word timings, then line timings, then plain words, then a model's
    /// guessed timings.
    static func rank(of result: LyricsResult) -> Int {
        if result.isWordSynced { return 3 }
        if result.machineTimed { return 0 }
        if result.isTimed { return 2 }
        return 1
    }

    static func seconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1.0e18
    }

    private let providers: [LyricsSource: any LyricsProvider]
    private let identifier: (any LyricsRecordingIdentifier)?
    /// Where found lyrics, and the provider a listener picked for a song, are kept for a track
    /// with no connection; nil keeps nothing.
    let store: LyricsDiskStore?
    private let recordings = LyricsISRCMemory(capacity: 100)

    /// - Parameters:
    ///   - session: the session every built-in provider uses.
    ///   - innerTube: the client the two YouTube sources use; an anonymous
    ///     `LyricsWebRemixClient` on `session` by default.
    ///   - overrides: providers to use instead of the built-in ones, by source.
    ///   - identifier: what settles the recording before the race; the built-in BiniLyrics
    ///     provider by default.
    public init(
        session: URLSession = BitChordHTTP.session,
        innerTube: (any LyricsInnerTubeClient)? = nil,
        overrides: [LyricsSource: any LyricsProvider] = [:],
        identifier: (any LyricsRecordingIdentifier)? = nil,
        store: LyricsDiskStore? = nil
    ) {
        self.store = store
        let innerTube = innerTube ?? LyricsWebRemixClient(session: session)
        let documents = LyricsDocuments(session: session)
        let bini = BiniLyricsProvider(session: session, documents: documents)
        var providers: [LyricsSource: any LyricsProvider] = [
            .lrcRed: LrcRedProvider(session: session, documents: documents),
            .biniLyrics: bini,
            .betterLyrics: BetterLyricsProvider(endpoint: .apple, session: session),
            .betterLyricsPortato: BetterLyricsProvider(endpoint: .portato, session: session),
            .lyricsPlus: LyricsPlusProvider(session: session),
            .simpMusic: SimpMusicProvider(session: session),
            .unison: UnisonProvider(session: session),
            .youtubeTranscript: YouTubeTranscriptLyricsProvider(client: innerTube),
            .youtubeMusic: YouTubeMusicLyricsProvider(client: innerTube),
            .megalobiz: MegalobizProvider(session: session),
            .kuGou: KuGouProvider(session: session),
            .lrcLib: LrcLibProvider(session: session),
            .genius: GeniusProvider(session: session),
        ]
        for (source, provider) in overrides { providers[source] = provider }
        self.providers = providers
        self.identifier = identifier ?? (overrides[.biniLyrics] == nil ? bini : overrides[.biniLyrics] as? any LyricsRecordingIdentifier)
    }

    /// Lyrics for `track` under the user's settings: nothing is contacted when synced lyrics
    /// are off or every source is unticked.
    public func lyrics(
        for track: LyricsTrack,
        preferences: LyricsPreferences,
        onEvent: (@Sendable (LyricsProviderEvent) async -> Void)? = nil
    ) async -> LyricsResult? {
        let found = await lyrics(
            for: track,
            sources: preferences.activeSources,
            order: preferences.sourceOrder,
            prioritizeSyllableSync: preferences.prioritizeSyllableSync,
            onEvent: onEvent
        )
        if let found {
            store?.save(found, for: track.videoId)
            return found
        }
        // Nothing came back (no connection, usually): what was found last time, if lyrics are on.
        // Only from a source that is still switched on, and reported the way a live answer is, so
        // the provider picker shows the row the panel credits. An earlier build may have saved
        // an instrumental's notice as its lyrics.
        guard !Task.isCancelled, let saved = store?.load(track.videoId), preferences.activeSources.contains(saved.source),
              !saved.lines.isInstrumentalNotice else { return nil }
        await onEvent?(.finished(saved.source, saved))
        return saved
    }

    /// Lyrics for `track`.
    ///
    /// `sources` is the user's pick; anything not in it, and any hidden source, is not
    /// contacted at all, and an empty set means no lyrics. `order` is tried first-to-last; a
    /// source missing from it falls in after everything named, in `LyricsSource`'s own order.
    ///
    /// `prioritizeSyllableSync` decides what happens once *something* has come back: off,
    /// the highest-priority source's own answer is taken as-is, word-synced or not. On, a
    /// merely line-synced answer is kept only as a fallback, and the search keeps going
    /// through the rest of `order` for a word-synced one.
    ///
    /// `onEvent` is awaited from each provider's own task — `.started` before it asks,
    /// `.finished` with its answer (nil for a genuine miss) before that answer is used, and
    /// `.cancelled` when it lost the race mid-flight. Every event is delivered before this
    /// returns, as Android's `coroutineScope` guaranteed.
    public func lyrics(
        for track: LyricsTrack,
        sources: Set<LyricsSource>,
        order: [LyricsSource] = LyricsSource.offered,
        prioritizeSyllableSync: Bool = false,
        onEvent: (@Sendable (LyricsProviderEvent) async -> Void)? = nil
    ) async -> LyricsResult? {
        let sequence = (order + LyricsSource.offered.filter { !order.contains($0) }).filter { sources.contains($0) && !$0.hidden }
        if sequence.isEmpty { return nil }

        // Every source but SimpMusic is asked for a name, and YouTube's is not the name
        // anyone catalogued. Cleaned once, here, rather than by whichever source thought to.
        var request = LyricsProviderRequest(
            videoId: track.videoId,
            title: track.title.forLyricsSearch,
            artist: track.artist.artistForLyricsSearch,
            durationMs: track.durationMs,
            album: track.album
        )

        // The recording, where the caller or an earlier lookup already named it, and the key it is
        // remembered under: the video at the length it was matched at.
        let recording = LyricsISRCMemory.key(videoId: track.videoId, durationMs: track.durationMs)
        let remembered = recordings[recording]
        let callerKnows = track.isrc.flatMap { $0.kIsBlank ? nil : $0 }

        // Settled *alongside* the words rather than ahead of them. The identification is one more
        // round trip to BiniLyrics, and making every source wait on it pays for that latency twice:
        // only the sources that can consume an ISRC wait for it, the rest start at once, and a
        // timeout on it costs the Apple-side matches their recording, not the whole panel its lines.
        let isrcLookup: Task<String?, Never>?
        if let known = callerKnows ?? remembered {
            request.isrc = known
            isrcLookup = nil
        } else if sequence.contains(.biniLyrics), let identifier {
            let identifyRequest = request
            let memory = recordings
            let key = recording
            isrcLookup = Task {
                let identified = (try? await withLyricsDeadline(Self.identifyTimeout) {
                    try await identifier.identify(identifyRequest)
                }) ?? nil
                guard let identified, !identified.kIsBlank else { return nil }
                memory[key] = identified
                return identified
            }
        } else {
            isrcLookup = nil
        }

        let started = request
        let geniusIndex = sequence.firstIndex(of: .genius)

        // The race, as it happens. Every source is asked at once and each answer is judged on
        // arrival, but priority still decides ties: once something usable is in hand the lookup
        // waits a short, rank-dependent grace for a higher-priority source before taking it, and
        // takes it at once when nothing ahead of it is still outstanding. What this replaces is
        // waiting the *whole* sequence in order, where a top source timing out after six seconds
        // held back an answer LRCLIB had given up in half a second.
        return await withTaskGroup(of: LyricsRaceEvent.self, returning: LyricsResult?.self) { group in
            for index in sequence.indices where sequence[index] != .genius {
                let source = sequence[index]
                group.addTask { [self] in
                    .answer(index, await race(source, request: started,
                                              isrcLookup: Self.isrcSources.contains(source) ? isrcLookup : nil,
                                              onEvent: onEvent))
                }
            }

            var best: LyricsBest?
            var reported: Set<Int> = []
            var deadline: ContinuousClock.Instant?
            var othersLeft = sequence.indices.filter { sequence[$0] != .genius }.count
            var geniusStarted = geniusIndex == nil
            var armed = false
            var pendingProviders = othersLeft

            let higherPending: (Int) -> Bool = { index in
                (0..<index).contains { position in
                    if let geniusIndex, position == geniusIndex { return false }
                    return !reported.contains(position)
                }
            }

            raceLoop: while true {
                let now = ContinuousClock.now
                var wait = Self.lookupCeiling
                if let deadline {
                    guard deadline > now else { break raceLoop }
                    wait = Self.seconds(deadline - now)
                }
                if !armed {
                    armed = true
                    let sleepFor = wait
                    group.addTask {
                        try? await Task.sleep(for: .seconds(sleepFor))
                        return .tick
                    }
                }
                guard !Task.isCancelled, let event = await group.next() else { break raceLoop }
                armed = false
                switch event {
                case .tick:
                    // A tick from a deadline that has since moved on is not the one we wait for.
                    if let deadline, ContinuousClock.now < deadline { continue }
                    if let best {
                        group.cancelAll()
                        return best.result
                    }
                    // Nothing has answered inside the ceiling: a miss, reported now rather than
                    // after every source has timed out on its own.
                    group.cancelAll()
                    return nil
                case let .answer(index, found):
                    reported.insert(index)
                    pendingProviders -= 1
                    if sequence[index] != .genius { othersLeft -= 1 }
                    if let found {
                        let rank = Self.rank(of: found)
                        let improves = best.map { rank > $0.rank || (rank == $0.rank && index < $0.index) } ?? true
                        if improves {
                            best = LyricsBest(index: index, rank: rank, result: found)
                            let patience = Self.patience(rank: rank, prioritizeSyllableSync: prioritizeSyllableSync)
                            let proposed = ContinuousClock.now + .seconds(patience)
                            deadline = deadline.map { min($0, proposed) } ?? proposed
                        }
                    }
                    // Nothing still outstanding ahead of the best answer can beat it: take it.
                    if let best, !higherPending(best.index) {
                        group.cancelAll()
                        return best.result
                    }
                    if pendingProviders == 0 {
                        group.cancelAll()
                        return best?.result
                    }
                    if best == nil, othersLeft == 0, !geniusStarted, let index = geniusIndex {
                        geniusStarted = true
                        pendingProviders += 1
                        let source = sequence[index]
                        group.addTask { [self] in
                            .answer(index, await race(source, request: started, isrcLookup: nil, onEvent: onEvent))
                        }
                    }
                }
            }
            group.cancelAll()
            return best?.result
        }
    }

    /// One source's attempt with its share of the budget: a hard ceiling on the whole attempt
    /// (some providers make two or three requests), and an ISRC when this is a source that can use
    /// one and one is still being worked out.
    private func race(
        _ source: LyricsSource,
        request: LyricsProviderRequest,
        isrcLookup: Task<String?, Never>?,
        onEvent: (@Sendable (LyricsProviderEvent) async -> Void)?
    ) async -> LyricsResult? {
        var request = request
        if let isrcLookup, let isrc = await isrcLookup.value, !isrc.kIsBlank { request.isrc = isrc }
        return (try? await withLyricsDeadline(Self.sourceDeadline) {
            await self.attempt(source, request: request, onEvent: onEvent)
        }) ?? nil
    }

    /// One provider's attempt, reported as it goes.
    private func attempt(
        _ source: LyricsSource,
        request: LyricsProviderRequest,
        onEvent: (@Sendable (LyricsProviderEvent) async -> Void)?
    ) async -> LyricsResult? {
        await onEvent?(.started(source))
        guard let provider = providers[source] else {
            await onEvent?(.finished(source, nil))
            return nil
        }
        do {
            let answer = try await provider.lyrics(for: request)
            // A cancelled request surfaces as a miss from the HTTP layer; tell the two apart.
            if Task.isCancelled {
                await onEvent?(.cancelled(source))
                return nil
            }
            if let isrc = answer?.isrc { recordings[LyricsISRCMemory.key(videoId: request.videoId, durationMs: request.durationMs)] = isrc }
            let found = answer.flatMap { $0.lines.isInstrumentalNotice ? nil : Self.result(source, $0.lines, machineTimed: $0.machineTimed) }
            lyricsLog.debug("\(source.rawValue, privacy: .public): \(found.map { "\($0.lines.count) lines, word-synced \($0.isWordSynced)" } ?? "miss", privacy: .public)")
            await onEvent?(.finished(source, found))
            return found
        } catch {
            if Task.isCancelled || error is CancellationError {
                await onEvent?(.cancelled(source))
            } else {
                lyricsLog.debug("\(source.rawValue, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                await onEvent?(.finished(source, nil))
            }
            return nil
        }
    }

    /// Whichever source won, its lines get the same last pass: the answering vocal split
    /// off the lead so it can be drawn under it, and a last word stamped with no length given
    /// one. Done here rather than in each parser because most write the answering vocal as a
    /// bracket and only TTML knows it structurally (`withBackgroundVocals` leaves that one's
    /// own split alone), and any source's timings may be machine-made.
    static func result(_ source: LyricsSource, _ lines: [LyricLine], machineTimed: Bool = false) -> LyricsResult {
        LyricsResult(source: source, lines: lines.withBackgroundVocals().holdingClippedLastWords(), machineTimed: machineTimed)
    }

    /// The recording remembered for `track` at its length, if any lookup has worked it out.
    public func rememberedISRC(for track: LyricsTrack) -> String? {
        recordings[LyricsISRCMemory.key(videoId: track.videoId, durationMs: track.durationMs)]
    }
}

extension Array where Element == LyricLine {
    /// KuGou and QQ answer a song with no words with one line, "纯音乐，请欣赏" ("pure music,
    /// please enjoy") or a longer wording of it, and other sources relay those catalogues.
    /// An answer made of nothing but that notice is no lyrics, so the next source gets a turn.
    var isInstrumentalNotice: Bool {
        let sung = map(\.text.kTrimmed).filter { !$0.isEmpty }
        return !sung.isEmpty && sung.allSatisfy { instrumentalNotice.containsMatch(in: $0) }
    }
}

private let instrumentalNotice = LyricsRegex("纯音乐.*欣赏")

/// The recording behind a video id at a length, once something has worked it out.
///
/// Bounded, least-recently-used, and in memory only. This is a shortcut, not a store:
/// losing it costs one fuzzy match, and keeping it on disk would mean keeping a wrong answer
/// on disk too.
final class LyricsISRCMemory: Sendable {
    private struct State {
        var order: [String] = []
        var values: [String: String] = [:]
    }

    private let capacity: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(capacity: Int) { self.capacity = capacity }

    /// A video's copies can differ in length and in recording, so each length is its own entry.
    static func key(videoId: String, durationMs: Int) -> String { videoId.isEmpty ? "" : "\(videoId) \(durationMs)" }

    subscript(key: String) -> String? {
        get {
            state.withLock { state in
                guard let value = state.values[key] else { return nil }
                state.order.removeAll { $0 == key }
                state.order.append(key)
                return value
            }
        }
        set {
            guard let newValue, !newValue.kIsBlank, !key.isEmpty else { return }
            let capacity = capacity
            state.withLock { state in
                state.values[key] = newValue
                state.order.removeAll { $0 == key }
                state.order.append(key)
                while state.order.count > capacity {
                    state.values[state.order.removeFirst()] = nil
                }
            }
        }
    }
}

/// What the race reports back: one source's final answer (nil for a miss), or a deadline passing.
private enum LyricsRaceEvent: Sendable {
    case answer(Int, LyricsResult?)
    case tick
}

/// The best answer so far, by how good it is and then by the user's priority order.
private struct LyricsBest {
    let index: Int
    let rank: Int
    let result: LyricsResult
}
