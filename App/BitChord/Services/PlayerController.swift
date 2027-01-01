e (String, LikeStatus) async throws -> Void)?
    /// Finds the song ↔ music video counterpart of a track (InnerTube's resolveAudio/resolveVideo).
    /// Cancellation is propagated so a lookup for a row the listener left stops its network work.
    @ObservationIgnored var versionFinder: (@MainActor (Song) async throws -> Song?)?
    /// Measures the offset between two versions (Automix's VersionAudioAligner), in ms.
    @ObservationIgnored var versionAligner: (@MainActor (Song, Song) async -> Int64?)?
    /// Whether a Listen Together party member put the current track on, for "Played by".
    @ObservationIgnored var playedBy: (@MainActor (Song) -> String?)?
    /// The second look for a better copy of a track that started below what was asked for
    /// (PlaybackPolicy's QualityUpgrade). Nil: no upgrades (tests that don't ask for them).
    @ObservationIgnored var qualityUpgrades: QualityUpgradeController? {
        didSet { qualityUpgrades?.player = self }
    }
    /// Automix's planner, for its analysis readout (``automixPair``).
    @ObservationIgnored weak var automix: AutomixTransitionPlanner?
    /// Listen Together's say over play and pause (``ListenTogetherSession``): true means the party
    /// handled the press (a locked listener's own pause, or a play held for the party's start).
    @ObservationIgnored var partyTransport: (@MainActor (_ playing: Bool) async -> Bool)?
    /// Tells Listen Together the listener moved the playhead, so the party follows.
    @ObservationIgnored var partySeekIntent: (@MainActor () -> Void)?
    @ObservationIgnored private var observers: [ObjectIdentifier: PlaybackEventObserver] = [:]
    @ObservationIgnored private var trackers: [ChangeTracker] = []

    // MARK: Observable state

    /// The resolved stream behind the current track: its source and declared format (stats for
    /// nerds), loudness. Nil until the stream resolves, and for files on the device.
    private(set) var currentStream: ResolvedStream?
    /// The latest queue action's notice, for the toast above the mini player.
    var notice: QueueNotice?
    /// A version swap (song ↔ video, revert, upgrade) is under way.
    private(set) var isSwappingVersion = false
    /// How far the last song ↔ music video switch got lining the two cuts up (fetching,
    /// measuring, aligned with its offset, failed), for stats for nerds. Scoped to its pair: a
    /// view should ignore a status whose ids don't name the playing track.
    var versionAlignment: VersionAlignmentStatus?
    /// In a Listen Together party: transitions stay off (every device must change track at the
    /// same moment) and Automix measures nothing.
    var isInParty = false {
        didSet {
            if isInParty { karaoke?.stop() }
            updateTransitionSuspension()
        }
    }
    /// The active stem-separation session, if one is running.
    var karaoke: KaraokePlayback?
    /// Device/thermal/memory checks for the SCNet model.
    let karaokeSafety = KaraokeSafety()
    /// In-flight model release after a Karaoke session stops.
    var karaokeRelease: Task<Void, Never>?

    /// Set while the queue follows a move the engine already made, so the queue's report of it
    /// isn't loaded into the engine a second time.
    @ObservationIgnored private var followingEngine = false
    @ObservationIgnored private var lastStartedSong: Song?
    /// The row whose other cut a version swap is loading (Android's `swappingMediaId`): when that
    /// row starts, the listen it carries on must not be booked as a new play. Consumed by the next
    /// start, whatever it is, so a swap whose load failed can never swallow the track after it.
    @ObservationIgnored private var swappedRow: (queueEntryId: String?, videoId: String)?
    /// The last checkpointed position of each item, in ms. The engine resets its own `position`
    /// before announcing a track it had to open itself (nothing preloaded, or a skip), so the
    /// track that just ended is r