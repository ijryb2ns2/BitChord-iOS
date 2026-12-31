 catch let error as InnerTubeError where error.isAuthRejection {
            // Context cookies can rotate while the app is alive. Refresh once and retry.
            guard await client.isSignedIn else {
                DebugLog.w(Self.log, "\(label) failed: \(error.localizedDescription)")
                throw error
            }
            DebugLog.w(Self.log, "\(label) rejected; refreshing active session context once")
            await client.refreshSessionScope()
            do {
                return try await block()
            } catch {
                DebugLog.w(Self.log, "\(label) failed: \(error.localizedDescription)")
                throw error
            }
        } catch {
            if !(error is CancellationError) { DebugLog.w(Self.log, "\(label) failed: \(error.localizedDescription)") }
            throw error
        }
    }
}

/// The Lyrics tab's text for one video.
public struct YouTubeMusicLyrics: Hashable, Sendable {
    /// Non-blank lines, in order. The tab is untimed.
    public var lines: [String]
    /// The credit line under the lyrics ("Source: Musixmatch"), when present.
    public var source: String?

    public init(lines: [String], source: String?) {
        self.lines = lines
        self.source = source
    }
}

/// The repository's in-memory caches, behind an actor so concurrent screens can share them.
private actor RepositoryCaches {
    private var moodGenreShelves: [String: [HomeShelf]] = [:]
    /// Includes unchanged video fallbacks as well as matches: the queue prefetcher asks before a
    /// track becomes current, and remembering its answer makes the player switch use the exact
    /// rendition whose bytes were warmed.
    private var audioVersions: [String: Song] = [:]
    /// Video lookups from audio tracks; a stored nil means "no video found".
    private var videoVersions: [String: VideoLookup] = [:]

    struct VideoLookup { let song: Song? }

    func moodGenre(_ key: String) -> [HomeShelf]? { moodGenreShelves[key] }
    func storeMoodGenre(_ shelves: [HomeShelf], for key: String) {
        if moodGenreShelves[key] == nil { moodGenreShelves[key] = shelves }
    }
    func audioVersion(_ id: String) -> Song? { audioVersions[id] }
    func storeAudioVersion(_ song: Song, for id: String) { audioVersions[id] = song }
    func videoVersion(_ id: String) -> VideoLookup? { videoVersions[id] }
    func storeVideoVersion(_ song: Song?, for id: String) { videoVersions[id] = VideoLookup(song: song) }
}
