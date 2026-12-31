import AudioCache
import AudioDSP
import BitChordCore
import Combine
import Foundation
import Observation
import Playback
import PlaybackQueue
import SwiftUI

@MainActor
@Observable
final class AppModel {
    var settings: AppSettings
    var player: PlayerController
    var library: LibraryStore
    var downloads: DownloadLibrary
    var offlineBackup: OfflineBackupController
    var repository: SongRepository
    var sourceRegistry: SourceRegistry
    var lyrics: LyricsController
    var translation: TranslationController
    var lyricsShare: LyricsShareController
    var karaokeModel: KaraokeModel
    var karaokeDownloadProgress: Double?
    var karaokeDownloadError: String?
    var automix: AutomixController?
    var connect: BitChordConnectController?
    var driveBackup: GoogleDriveBackupController?
    var radio: RadioController
    var topPicks: TopPicksController
    var artist: ArtistController
    var album: AlbumController
    var search: SearchController
    var home: HomeController
    var history: PlaybackHistory
    var scrobble: ScrobbleController
    var party: ListenTogetherController?
    var discord: DiscordPresence?
    var replay: ReplayController?
    var watch: WatchPlayback?
    var widget: WidgetPlayback?
    var palettes: PaletteStore
    var audioCache: AudioCache
    var audioSession: AudioSessionController
    var network: NetworkMonitor
    var theme: ThemeController
    var toast: ToastCenter
    var router: NavigationRouter
    var sheetDismissal: SheetDismissal
    var nowPlayingModel: NowPlayingModel
    var nowPlayingPresentation: NowPlayingPresentation
    var nowPlayingLayout: NowPlayingLayout
    var nowPlayingMetrics: NowPlayingMetrics
    var nowPlayingGestures: NowPlayingGestures
    var nowPlayingMotion: NowPlayingMotion
    var nowPlayingChrome: NowPlayingChrome
    var nowPlayingArtwork: NowPlayingArtwork
    var nowPlayingQueue: NowPlayingQueue
    var nowPlayingLyrics: NowPlayingLyrics
    var nowPlayingAudio: NowPlayingAudio
    var nowPlayingVideo: NowPlayingVideo
    var nowPlayingAutomix: NowPlayingAutomix
    var nowPlayingParty: NowPlayingParty
    var nowPlayingSleep: NowPlayingSleep
    var nowPlayingQuality: NowPlayingQuality
    var nowPlayingTransitions: NowPlayingTransitions
    var nowPlayingShare: NowPlayingShare
    var nowPlayingScrubber: NowPlayingScrubber
    var nowPlayingVolume: NowPlayingVolume
    var nowPlayingSleepTimer: NowPlayingSleepTimer
    var nowPlayingFavorites: NowPlayingFavorites
    var nowPlayingActions: NowPlayingActions
    var nowPlayingHistory: NowPlayingHistory
    var nowPlayingCover: NowPlayingCover
    var nowPlayingCanvas: NowPlayingCanvas
    var nowPlayingBackground: NowPlayingBackground
    var nowPlayingVideoSurface: NowPlayingVideoSurface
    var nowPlayingAutomixCapsule: NowPlayingAutomixCapsule
    var nowPlayingLyricsPanel: NowPlayingLyricsPanel
    var nowPlayingQueuePanel: NowPlayingQueuePanel
    var nowPlayingArtworkFrame: NowPlayingArtworkFrame
    var nowPlayingLayoutMetrics: NowPlayingLayoutMetrics
    var nowPlayingSafeArea: NowPlayingSafeArea
    var nowPlayingGestureState: NowPlayingGestureState
    var nowPlayingPresentationState: NowPlayingPresentationState
    var nowPlayingPaneState: NowPlayingPaneState
    var nowPlayingControlsState: NowPlayingControlsState
    var nowPlayingScrubState: NowPlayingScrubState
    var nowPlayingVolumeState: NowPlayingVolumeState
    var nowPlayingSleepState: NowPlayingSleepState
    var nowPlayingVideoState: NowPlayingVideoState
    var nowPlayingAutomixState: NowPlayingAutomixState
    var nowPlayingLyricsState: NowPlayingLyricsState
    var nowPlayingQueueState: NowPlayingQueueState
    var nowPlayingArtworkState: NowPlayingArtworkState
    var nowPlayingCanvasState: NowPlayingCanvasState
    var nowPlayingBackgroundState: NowPlayingBackgroundState
    var nowPlayingShareState: NowPlayingShareState
    var nowPlayingActionState: NowPlayingActionState
    var nowPlayingHistoryState: NowPlayingHistoryState
    var nowPlayingQualityState: NowPlayingQualityState
    var nowPlayingTransitionState: NowPlayingTransitionState
    var nowPlayingPartyState: NowPlayingPartyState
    var nowPlayingFavoritesState: NowPlayingFavoritesState
    var nowPlayingSleepTimerState: NowPlayingSleepTimerState
    var nowPlayingCoverState: NowPlayingCoverState
    var nowPlayingVideoSurfaceState: NowPlayingVideoSurfaceState
    var nowPlayingAutomixCapsuleState: NowPlayingAutomixCapsuleState
    var nowPlayingLyricsPanelState: NowPlayingLyricsPanelState
    var nowPlayingQueuePanelState: NowPlayingQueuePanelState
    var nowPlayingArtworkFrameState: NowPlayingArtworkFrameState
    var nowPlayingLayoutMetricsState: NowPlayingLayoutMetricsState
    var nowPlayingSafeAreaState: NowPlayingSafeAreaState
    var nowPlayingGestureStateObject: NowPlayingGestureStateObject
    var nowPlayingPresentationStateObject: NowPlayingPresentationStateObject
    var nowPlayingPaneStateObject: NowPlayingPaneStateObject
    var nowPlayingControlsStateObject: NowPlayingControlsStateObject
    var nowPlayingScrubStateObject: NowPlayingScrubStateObject
    var nowPlayingVolumeStateObject: NowPlayingVolumeStateObject
    var nowPlayingSleepStateObject: NowPlayingSleepStateObject
    var nowPlayingVideoStateObject: NowPlayingVideoStateObject
    var nowPlayingAutomixStateObject: NowPlayingAutomixStateObject
    var nowPlayingLyricsStateObject: NowPlayingLyricsStateObject
    var nowPlayingQueueStateObject: NowPlayingQueueStateObject
    var nowPlayingArtworkStateObject: NowPlayingArtworkStateObject
    var nowPlayingCanvasStateObject: NowPlayingCanvasStateObject
    var nowPlayingBackgroundStateObject: NowPlayingBackgroundStateObject
    var nowPlayingShareStateObject: NowPlayingShareStateObject
    var nowPlayingActionStateObject: NowPlayingActionStateObject
    var nowPlayingHistoryStateObject: NowPlayingHistoryStateObject
    var nowPlayingQualityStateObject: NowPlayingQualityStateObject
    var nowPlayingTransitionStateObject: NowPlayingTransitionStateObject
    var nowPlayingPartyStateObject: NowPlayingPartyStateObject
    var nowPlayingFavoritesStateObject: NowPlayingFavoritesStateObject
    var nowPlayingSleepTimerStateObject: NowPlayingSleepTimerStateObject
    var nowPlayingCoverStateObject: NowPlayingCoverStateObject
    var nowPlayingVideoSurfaceStateObject: NowPlayingVideoSurfaceStateObject
    var nowPlayingAutomixCapsuleStateObject: NowPlayingAutomixCapsuleStateObject
    var nowPlayingLyricsPanelStateObject: NowPlayingLyricsPanelStateObject
    var nowPlayingQueuePanelStateObject: NowPlayingQueuePanelStateObject
    var nowPlayingArtworkFrameStateObject: NowPlayingArtworkFrameStateObject
    var nowPlayingLayoutMetricsStateObject: NowPlayingLayoutMetricsStateObject
    var nowPlayingSafeAreaStateObject: NowPlayingSafeAreaStateObject

    private var karaokeProgressObserver: UUID?
    private var karaokeDownloadTask: Task<Void, Error>?
    private var cancellables = Set<AnyCancellable>()

    static weak var current: AppModel?

    init(
        settings: AppSettings = .shared,
        player: PlayerController? = nil,
        library: LibraryStore? = nil,
        downloads: DownloadLibrary? = nil,
        offlineBackup: OfflineBackupController? = nil,
        repository: SongRepository? = nil,
        sourceRegistry: SourceRegistry? = nil,
        lyrics: LyricsController? = nil,
        translation: TranslationController? = nil,
        lyricsShare: LyricsShareController? = nil,
        karaokeModel: KaraokeModel? = nil,
        automix: AutomixController? = nil,
        connect: BitChordConnectController? = nil,
        driveBackup: GoogleDriveBackupController? = nil,
        radio: RadioController? = nil,
        topPicks: TopPicksController? = nil,
        artist: ArtistController? = nil,
        album: AlbumController? = nil,
        search: SearchController? = nil,
        home: HomeController? = nil,
        history: PlaybackHistory? = nil,
        scrobble: ScrobbleController? = nil,
        party: ListenTogetherController? = nil,
        discord: DiscordPresence? = nil,
        replay: ReplayController? = nil,
        watch: WatchPlayback? = nil,
        widget: WidgetPlayback? = nil,
        palettes: PaletteStore? = nil,
        audioCache: AudioCache? = nil,
        audioSession: AudioSessionController? = nil,
        network: NetworkMonitor? = nil,
        theme: ThemeController? = nil,
        toast: ToastCenter? = nil,
        router: NavigationRouter? = nil,
        sheetDismissal: SheetDismissal? = nil,
        nowPlayingModel: NowPlayingModel? = nil,
        nowPlayingPresentation: NowPlayingPresentation? = nil,
        nowPlayingLayout: NowPlayingLayout? = nil,
        nowPlayingMetrics: NowPlayingMetrics? = nil,
        nowPlayingGestures: NowPlayingGestures? = nil,
        nowPlayingMotion: NowPlayingMotion? = nil,
        nowPlayingChrome: NowPlayingChrome? = nil,
        nowPlayingArtwork: NowPlayingArtwork? = nil,
        nowPlayingQueue: NowPlayingQueue? = nil,
        nowPlayingLyrics: NowPlayingLyrics? = nil,
        nowPlayingAudio: NowPlayingAudio? = nil,
        nowPlayingVideo: NowPlayingVideo? = nil,
        nowPlayingAutomix: NowPlayingAutomix? = nil,
        nowPlayingParty: NowPlayingParty? = nil,
        nowPlayingSleep: NowPlayingSleep? = nil,
        nowPlayingQuality: NowPlayingQuality? = nil,
        nowPlayingTransitions: NowPlayingTransitions? = nil,
        nowPlayingShare: NowPlayingShare? = nil,
        nowPlayingScrubber: NowPlayingScrubber? = nil,
        nowPlayingVolume: NowPlayingVolume? = nil,
        nowPlayingSleepTimer: NowPlayingSleepTimer? = nil,
        nowPlayingFavorites: NowPlayingFavorites? = nil,
        nowPlayingActions: NowPlayingActions? = nil,
        nowPlayingHistory: NowPlayingHistory? = nil,
        nowPlayingCover: NowPlayingCover? = nil,
        nowPlayingCanvas: NowPlayingCanvas? = nil,
        nowPlayingBackground: NowPlayingBackground? = nil,
        nowPlayingVideoSurface: NowPlayingVideoSurface? = nil,
        nowPlayingAutomixCapsule: NowPlayingAutomixCapsule? = nil,
        nowPlayingLyricsPanel: NowPlayingLyricsPanel? = nil,
        nowPlayingQueuePanel: NowPlayingQueuePanel? = nil,
        nowPlayingArtworkFrame: NowPlayingArtworkFrame? = nil,
        nowPlayingLayoutMetrics: NowPlayingLayoutMetrics? = nil,
        nowPlayingSafeArea: NowPlayingSafeArea? = nil,
        nowPlayingGestureState: NowPlayingGestureState? = nil,
        nowPlayingPresentationState: NowPlayingPresentationState? = nil,
        nowPlayingPaneState: NowPlayingPaneState? = nil,
        nowPlayingControlsState: NowPlayingControlsState? = nil,
        nowPlayingScrubState: NowPlayingScrubState? = nil,
        nowPlayingVolumeState: NowPlayingVolumeState? = nil,
        nowPlayingSleepState: NowPlayingSleepState? = nil,
        nowPlayingVideoState: NowPlayingVideoState? = nil,
        nowPlayingAutomixState: NowPlayingAutomixState? = nil,
        nowPlayingLyricsState: NowPlayingLyricsState? = nil,
        nowPlayingQueueState: NowPlayingQueueState? = nil,
        nowPlayingArtworkState: NowPlayingArtworkState? = nil,
        nowPlayingCanvasState: NowPlayingCanvasState? = nil,
        nowPlayingBackgroundState: NowPlayingBackgroundState? = nil,
        nowPlayingShareState: NowPlayingShareState? = nil,
        nowPlayingActionState: NowPlayingActionState? = nil,
        nowPlayingHistoryState: NowPlayingHistoryState? = nil,
        nowPlayingQualityState: NowPlayingQualityState? = nil,
        nowPlayingTransitionState: NowPlayingTransitionState? = nil,
        nowPlayingPartyState: NowPlayingPartyState? = nil,
        nowPlayingFavoritesState: NowPlayingFavoritesState? = nil,
        nowPlayingSleepTimerState: NowPlayingSleepTimerState? = nil,
        nowPlayingCoverState: NowPlayingCoverState? = nil,
        nowPlayingVideoSurfaceState: NowPlayingVideoSurfaceState? = nil,
        nowPlayingAutomixCapsuleState: NowPlayingAutomixCapsuleState? = nil,
        nowPlayingLyricsPanelState: NowPlayingLyricsPanelState? = nil,
        nowPlayingQueuePanelState: NowPlayingQueuePanelState? = nil,
        nowPlayingArtworkFrameState: NowPlayingArtworkFrameState? = nil,
        nowPlayingLayoutMetricsState: NowPlayingLayoutMetricsState? = nil,
        nowPlayingSafeAreaState: NowPlayingSafeAreaState? = nil,
        nowPlayingGestureStateObject: NowPlayingGestureStateObject? = nil,
        nowPlayingPresentationStateObject: NowPlayingPresentationStateObject? = nil,
        nowPlayingPaneStateObject: NowPlayingPaneStateObject? = nil,
        nowPlayingControlsStateObject: NowPlayingControlsStateObject? = nil,
        nowPlayingScrubStateObject: NowPlayingScrubStateObject? = nil,
        nowPlayingVolumeStateObject: NowPlayingVolumeStateObject? = nil,
        nowPlayingSleepStateObject: NowPlayingSleepStateObject? = nil,
        nowPlayingVideoStateObject: NowPlayingVideoStateObject? = nil,
        nowPlayingAutomixStateObject: NowPlayingAutomixStateObject? = nil,
        nowPlayingLyricsStateObject: NowPlayingLyricsStateObject? = nil,
        nowPlayingQueueStateObject: NowPlayingQueueStateObject? = nil,
        nowPlayingArtworkStateObject: NowPlayingArtworkStateObject? = nil,
        nowPlayingCanvasStateObject: NowPlayingCanvasStateObject? = nil,
        nowPlayingBackgroundStateObject: NowPlayingBackgroundStateObject? = nil,
        nowPlayingShareStateObject: NowPlayingShareStateObject? = nil,
        nowPlayingActionStateObject: NowPlayingActionStateObject? = nil,
        nowPlayingHistoryStateObject: NowPlayingHistoryStateObject? = nil,
        nowPlayingQualityStateObject: NowPlayingQualityStateObject? = nil,
        nowPlayingTransitionStateObject: NowPlayingTransitionStateObject? = nil,
        nowPlayingPartyStateObject: NowPlayingPartyStateObject? = nil,
        nowPlayingFavoritesStateObject: NowPlayingFavoritesStateObject? = nil,
        nowPlayingSleepTimerStateObject: NowPlayingSleepTimerStateObject? = nil,
        nowPlayingCoverStateObject: NowPlayingCoverStateObject? = nil,
        nowPlayingVideoSurfaceStateObject: NowPlayingVideoSurfaceStateObject? = nil,
        nowPlayingAutomixCapsuleStateObject: NowPlayingAutomixCapsuleStateObject? = nil,
        nowPlayingLyricsPanelStateObject: NowPlayingLyricsPanelStateObject? = nil,
        nowPlayingQueuePanelStateObject: NowPlayingQueuePanelStateObject? = nil,
        nowPlayingArtworkFrameStateObject: NowPlayingArtworkFrameStateObject? = nil,
        nowPlayingLayoutMetricsStateObject: NowPlayingLayoutMetricsStateObject? = nil,
        nowPlayingSafeAreaStateObject: NowPlayingSafeAreaStateObject? = nil
    ) {
        self.settings = settings
        self.library = library ?? LibraryStore()
        self.downloads = downloads ?? DownloadLibrary()
        self.offlineBackup = offlineBackup ?? OfflineBackupController(downloadLibrary: self.downloads)
        self.repository = repository ?? SongRepository(library: self.library)
        self.sourceRegistry = sourceRegistry ?? SourceRegistry()
        self.lyrics = lyrics ?? LyricsController()
        self.translation = translation ?? TranslationController()
        self.lyricsShare = lyricsShare ?? LyricsShareController()
        self.karaokeModel = karaokeModel ?? KaraokeModel(source: nil)
        self.automix = automix
        self.connect = connect
        self.driveBackup = driveBackup
        self.radio = radio ?? RadioController()
        self.topPicks = topPicks ?? TopPicksController()
        self.artist = artist ?? ArtistController()
        self.album = album ?? AlbumController()
        self.search = search ?? SearchController()
        self.home = home ?? HomeController()
        self.history = history ?? PlaybackHistory()
        self.scrobble = scrobble ?? ScrobbleController()
        self.party = party
        self.discord = discord
        self.replay = replay
        self.watch = watch
        self.widget = widget
        self.palettes = palettes ?? PaletteStore()
        self.audioCache = audioCache ?? AudioCache()
        self.audioSession = audioSession ?? AudioSessionController()
        self.network = network ?? NetworkMonitor()
        self.theme = theme ?? ThemeController()
        self.toast = toast ?? ToastCenter()
        self.router = router ?? NavigationRouter()
        self.sheetDismissal = sheetDismissal ?? SheetDismissal()
        self.nowPlayingModel = nowPlayingModel ?? NowPlayingModel()
        self.nowPlayingPresentation = nowPlayingPresentation ?? NowPlayingPresentation()
        self.nowPlayingLayout = nowPlayingLayout ?? NowPlayingLayout()
        self.nowPlayingMetrics = nowPlayingMetrics ?? NowPlayingMetrics()
        self.nowPlayingGestures = nowPlayingGestures ?? NowPlayingGestures()
        self.nowPlayingMotion = nowPlayingMotion ?? NowPlayingMotion()
        self.nowPlayingChrome = nowPlayingChrome ?? NowPlayingChrome()
        self.nowPlayingArtwork = nowPlayingArtwork ?? NowPlayingArtwork()
        self.nowPlayingQueue = nowPlayingQueue ?? NowPlayingQueue()
        self.nowPlayingLyrics = nowPlayingLyrics ?? NowPlayingLyrics()
        self.nowPlayingAudio = nowPlayingAudio ?? NowPlayingAudio()
        self.nowPlayingVideo = nowPlayingVideo ?? NowPlayingVideo()
        self.nowPlayingAutomix = nowPlayingAutomix ?? NowPlayingAutomix()
        self.nowPlayingParty = nowPlayingParty ?? NowPlayingParty()
        self.nowPlayingSleep = nowPlayingSleep ?? NowPlayingSleep()
        self.nowPlayingQuality = nowPlayingQuality ?? NowPlayingQuality()
        self.nowPlayingTransitions = nowPlayingTransitions ?? NowPlayingTransitions()
        self.nowPlayingShare = nowPlayingShare ?? NowPlayingShare()
        self.nowPlayingScrubber = nowPlayingScrubber ?? NowPlayingScrubber()
        self.nowPlayingVolume = nowPlayingVolume ?? NowPlayingVolume()
        self.nowPlayingSleepTimer = nowPlayingSleepTimer ?? NowPlayingSleepTimer()
        self.nowPlayingFavorites = nowPlayingFavorites ?? NowPlayingFavorites()
        self.nowPlayingActions = nowPlayingActions ?? NowPlayingActions()
        self.nowPlayingHistory = nowPlayingHistory ?? NowPlayingHistory()
        self.nowPlayingCover = nowPlayingCover ?? NowPlayingCover()
        self.nowPlayingCanvas = nowPlayingCanvas ?? NowPlayingCanvas()
        self.nowPlayingBackground = nowPlayingBackground ?? NowPlayingBackground()
        self.nowPlayingVideoSurface = nowPlayingVideoSurface ?? NowPlayingVideoSurface()
        self.nowPlayingAutomixCapsule = nowPlayingAutomixCapsule ?? NowPlayingAutomixCapsule()
        self.nowPlayingLyricsPanel = nowPlayingLyricsPanel ?? NowPlayingLyricsPanel()
        self.nowPlayingQueuePanel = nowPlayingQueuePanel ?? NowPlayingQueuePanel()
        self.nowPlayingArtworkFrame = nowPlayingArtworkFrame ?? NowPlayingArtworkFrame()
        self.nowPlayingLayoutMetrics = nowPlayingLayoutMetrics ?? NowPlayingLayoutMetrics()
        self.nowPlayingSafeArea = nowPlayingSafeArea ?? NowPlayingSafeArea()
        self.nowPlayingGestureState = nowPlayingGestureState ?? NowPlayingGestureState()
        self.nowPlayingPresentationState = nowPlayingPresentationState ?? NowPlayingPresentationState()
        self.nowPlayingPaneState = nowPlayingPaneState ?? NowPlayingPaneState()
        self.nowPlayingControlsState = nowPlayingControlsState ?? NowPlayingControlsState()
        self.nowPlayingScrubState = nowPlayingScrubState ?? NowPlayingScrubState()
        self.nowPlayingVolumeState = nowPlayingVolumeState ?? NowPlayingVolumeState()
        self.nowPlayingSleepState = nowPlayingSleepState ?? NowPlayingSleepState()
        self.nowPlayingVideoState = nowPlayingVideoState ?? NowPlayingVideoState()
        self.nowPlayingAutomixState = nowPlayingAutomixState ?? NowPlayingAutomixState()
        self.nowPlayingLyricsState = nowPlayingLyricsState ?? NowPlayingLyricsState()
        self.nowPlayingQueueState = nowPlayingQueueState ?? NowPlayingQueueState()
        self.nowPlayingArtworkState = nowPlayingArtworkState ?? NowPlayingArtworkState()
        self.nowPlayingCanvasState = nowPlayingCanvasState ?? NowPlayingCanvasState()
        self.nowPlayingBackgroundState = nowPlayingBackgroundState ?? NowPlayingBackgroundState()
        self.nowPlayingShareState = nowPlayingShareState ?? NowPlayingShareState()
        self.nowPlayingActionState = nowPlayingActionState ?? NowPlayingActionState()
        self.nowPlayingHistoryState = nowPlayingHistoryState ?? NowPlayingHistoryState()
        self.nowPlayingQualityState = nowPlayingQualityState ?? NowPlayingQualityState()
        self.nowPlayingTransitionState = nowPlayingTransitionState ?? NowPlayingTransitionState()
        self.nowPlayingPartyState = nowPlayingPartyState ?? NowPlayingPartyState()
        self.nowPlayingFavoritesState = nowPlayingFavoritesState ?? NowPlayingFavoritesState()
        self.nowPlayingSleepTimerState = nowPlayingSleepTimerState ?? NowPlayingSleepTimerState()
        self.nowPlayingCoverState = nowPlayingCoverState ?? NowPlayingCoverState()
        self.nowPlayingVideoSurfaceState = nowPlayingVideoSurfaceState ?? NowPlayingVideoSurfaceState()
        self.nowPlayingAutomixCapsuleState = nowPlayingAutomixCapsuleState ?? NowPlayingAutomixCapsuleState()
        self.nowPlayingLyricsPanelState = nowPlayingLyricsPanelState ?? NowPlayingLyricsPanelState()
        self.nowPlayingQueuePanelState = nowPlayingQueuePanelState ?? NowPlayingQueuePanelState()
        self.nowPlayingArtworkFrameState = nowPlayingArtworkFrameState ?? NowPlayingArtworkFrameState()
        self.nowPlayingLayoutMetricsState = nowPlayingLayoutMetricsState ?? NowPlayingLayoutMetricsState()
        self.nowPlayingSafeAreaState = nowPlayingSafeAreaState ?? NowPlayingSafeAreaState()
        self.nowPlayingGestureStateObject = nowPlayingGestureStateObject ?? NowPlayingGestureStateObject()
        self.nowPlayingPresentationStateObject = nowPlayingPresentationStateObject ?? NowPlayingPresentationStateObject()
        self.nowPlayingPaneStateObject = nowPlayingPaneStateObject ?? NowPlayingPaneStateObject()
        self.nowPlayingControlsStateObject = nowPlayingControlsStateObject ?? NowPlayingControlsStateObject()
        self.nowPlayingScrubStateObject = nowPlayingScrubStateObject ?? NowPlayingScrubStateObject()
        self.nowPlayingVolumeStateObject = nowPlayingVolumeStateObject ?? NowPlayingVolumeStateObject()
        self.nowPlayingSleepStateObject = nowPlayingSleepStateObject ?? NowPlayingSleepStateObject()
        self.nowPlayingVideoStateObject = nowPlayingVideoStateObject ?? NowPlayingVideoStateObject()
        self.nowPlayingAutomixStateObject = nowPlayingAutomixStateObject ?? NowPlayingAutomixStateObject()
        self.nowPlayingLyricsStateObject = nowPlayingLyricsStateObject ?? NowPlayingLyricsStateObject()
        self.nowPlayingQueueStateObject = nowPlayingQueueStateObject ?? NowPlayingQueueStateObject()
        self.nowPlayingArtworkStateObject = nowPlayingArtworkStateObject ?? NowPlayingArtworkStateObject()
        self.nowPlayingCanvasStateObject = nowPlayingCanvasStateObject ?? NowPlayingCanvasStateObject()
        self.nowPlayingBackgroundStateObject = nowPlayingBackgroundStateObject ?? NowPlayingBackgroundStateObject()
        self.nowPlayingShareStateObject = nowPlayingShareStateObject ?? NowPlayingShareStateObject()
        self.nowPlayingActionStateObject = nowPlayingActionStateObject ?? NowPlayingActionStateObject()
        self.nowPlayingHistoryStateObject = nowPlayingHistoryStateObject ?? NowPlayingHistoryStateObject()
        self.nowPlayingQualityStateObject = nowPlayingQualityStateObject ?? NowPlayingQualityStateObject()
        self.nowPlayingTransitionStateObject = nowPlayingTransitionStateObject ?? NowPlayingTransitionStateObject()
        self.nowPlayingPartyStateObject = nowPlayingPartyStateObject ?? NowPlayingPartyStateObject()
        self.nowPlayingFavoritesStateObject = nowPlayingFavoritesStateObject ?? NowPlayingFavoritesStateObject()
        self.nowPlayingSleepTimerStateObject = nowPlayingSleepTimerStateObject ?? NowPlayingSleepTimerStateObject()
        self.nowPlayingCoverStateObject = nowPlayingCoverStateObject ?? NowPlayingCoverStateObject()
        self.nowPlayingVideoSurfaceStateObject = nowPlayingVideoSurfaceStateObject ?? NowPlayingVideoSurfaceStateObject()
        self.nowPlayingAutomixCapsuleStateObject = nowPlayingAutomixCapsuleStateObject ?? NowPlayingAutomixCapsuleStateObject()
        self.nowPlayingLyricsPanelStateObject = nowPlayingLyricsPanelStateObject ?? NowPlayingLyricsPanelStateObject()
        self.nowPlayingQueuePanelStateObject = nowPlayingQueuePanelStateObject ?? NowPlayingQueuePanelStateObject()
        self.nowPlayingArtworkFrameStateObject = nowPlayingArtworkFrameStateObject ?? NowPlayingArtworkFrameStateObject()
        self.nowPlayingLayoutMetricsStateObject = nowPlayingLayoutMetricsStateObject ?? NowPlayingLayoutMetricsStateObject()
        self.nowPlayingSafeAreaStateObject = nowPlayingSafeAreaStateObject ?? NowPlayingSafeAreaStateObject()

        let engine = AudioPlayerEngine()
        let queue = PlaybackQueue()
        let video = VideoPlaybackCoordinator(resolver: sourceRegistry)
        self.player = player ?? PlayerController(
            engine: engine,
            queue: queue,
            settings: settings,
            sources: sourceRegistry,
            repository: repository,
            downloadLibrary: downloads,
            history: history,
            scrobbler: scrobble,
            discord: discord,
            replay: replay,
            watch: watch,
            widget: widget,
            party: party,
            video: video,
            appModel: self
        )
        self.player.bind(appModel: self)
        self.player.volume = settings.volume
        self.player.crossfadeEnabled = settings.crossfadeEnabled
        self.player.crossfadeDuration = settings.crossfadeDuration
        self.player.sleepTimer = SleepTimerController(minutes: settings.sleepTimerMinutes) { [weak self] in
            self?.player.pause()
        }
        self.player.karaokeSafety = KaraokeSafety()
        self.player.video.onIncomingVideoFailed = { [weak self] videoId, error in
            Task { @MainActor in
                self?.player.handleIncomingVideoFailure(videoId: videoId, error: error)
            }
        }

        if let automix {
            automix.engine = engine
            automix.queue = queue
            automix.delegate = self.player
            self.player.automix = automix
        }

        self.lyrics.onLyricsChange = { [weak self] song, lines, source in
            guard let self else { return }
            self.nowPlayingModel.updateLyrics(lines, source: source, for: song)
        }
        self.translation.onChange = { [weak self] in
            self?.nowPlayingModel.refreshLyricsTranslation()
        }
        self.queue.onCurrentChange = { [weak self] item in
            guard let self else { return }
            self.handleCurrentChange(item)
        }
        self.player.addObserver(self)
        self.player.addObserver(lyrics)
        self.player.addObserver(history)
        self.player.addObserver(scrobble)
        self.player.addObserver(discord)
        self.player.addObserver(replay)
        self.player.addObserver(watch)
        self.player.addObserver(widget)

        self.settings.$volume.sink { [weak self] value in
            self?.player.volume = value
        }.store(in: &cancellables)
        self.settings.$crossfadeEnabled.sink { [weak self] value in
            self?.player.crossfadeEnabled = value
        }.store(in: &cancellables)
        self.settings.$crossfadeDuration.sink { [weak self] value in
            self?.player.crossfadeDuration = value
        }.store(in: &cancellables)
        self.settings.$sleepTimerMinutes.sink { [weak self] minutes in
            self?.player.setSleepTimer(minutes: minutes)
        }.store(in: &cancellables)
        self.settings.$karaokeFeature.sink { [weak self] enabled in
            if !enabled { self?.player.stopKaraoke() }
        }.store(in: &cancellables)

        self.nowPlayingModel.bind(
            player: self.player,
            lyrics: self.lyrics,
            translation: self.translation,
            share: self.lyricsShare,
            settings: self.settings,
            router: self.router,
            toast: self.toast
        )
        self.nowPlayingPresentation.bind(router: self.router)
        self.nowPlayingLayout.bind(settings: self.settings)
        self.nowPlayingMetrics.bind(player: self.player)
        self.nowPlayingGestures.bind(router: self.router, model: self.nowPlayingModel)
        self.nowPlayingMotion.bind(model: self.nowPlayingModel)
        self.nowPlayingChrome.bind(model: self.nowPlayingModel, settings: self.settings)
        self.nowPlayingArtwork.bind(model: self.nowPlayingModel, player: self.player, palettes: self.palettes)
        self.nowPlayingQueue.bind(queue: queue, player: self.player, model: self.nowPlayingModel)
        self.nowPlayingLyrics.bind(lyrics: self.lyrics, translation: self.translation, model: self.nowPlayingModel)
        self.nowPlayingAudio.bind(player: self.player, settings: self.settings)
        self.nowPlayingVideo.bind(video: video, player: self.player, model: self.nowPlayingModel)
        self.nowPlayingAutomix.bind(automix: self.automix, player: self.player, model: self.nowPlayingModel)
        self.nowPlayingParty.bind(party: self.party, player: self.player, model: self.nowPlayingModel)
        self.nowPlayingSleep.bind(player: self.player, settings: self.settings, model: self.nowPlayingModel)
        self.nowPlayingQuality.bind(player: self.player, settings: self.settings, model: self.nowPlayingModel)
        self.nowPlayingTransitions.bind(player: self.player, model: self.nowPlayingModel)
        self.nowPlayingShare.bind(share: self.lyricsShare, model: self.nowPlayingModel, router: self.router)
        self.nowPlayingScrubber.bind(player: self.player, model: self.nowPlayingModel)
        self.nowPlayingVolume.bind(player: self.player, settings: self.settings)
        self.nowPlayingSleepTimer.bind(player: self.player, settings: self.settings)
        self.nowPlayingFavorites.bind(repository: self.repository, model: self.nowPlayingModel)
        self.nowPlayingActions.bind(player: self.player, router: self.router, toast: self.toast, model: self.nowPlayingModel)
        self.nowPlayingHistory.bind(history: self.history, model: self.nowPlayingModel)
        self.nowPlayingCover.bind(model: self.nowPlayingModel, palettes: self.palettes)
        self.nowPlayingCanvas.bind(model: self.nowPlayingModel, settings: self.settings)
        self.nowPlayingBackground.bind(model: self.nowPlayingModel, palettes: self.palettes)
        self.nowPlayingVideoSurface.bind(video: video, model: self.nowPlayingModel)
        self.nowPlayingAutomixCapsule.bind(automix: self.automix, player: self.player, model: self.nowPlayingModel)
        self.nowPlayingLyricsPanel.bind(model: self.nowPlayingModel, lyrics: self.lyrics, translation: self.translation, share: self.lyricsShare, settings: self.settings)
        self.nowPlayingQueuePanel.bind(queue: queue, player: self.player, model: self.nowPlayingModel)
        self.nowPlayingArtworkFrame.bind(model: self.nowPlayingModel, layout: self.nowPlayingLayout)
        self.nowPlayingLayoutMetrics.bind(layout: self.nowPlayingLayout, metrics: self.nowPlayingMetrics)
        self.nowPlayingSafeArea.bind(router: self.router)
        self.nowPlayingGestureState.bind(gestures: self.nowPlayingGestures)
        self.nowPlayingPresentationState.bind(presentation: self.nowPlayingPresentation)
        self.nowPlayingPaneState.bind(model: self.nowPlayingModel)
        self.nowPlayingControlsState.bind(chrome: self.nowPlayingChrome)
        self.nowPlayingScrubState.bind(scrubber: self.nowPlayingScrubber)
        self.nowPlayingVolumeState.bind(volume: self.nowPlayingVolume)
        self.nowPlayingSleepState.bind(sleep: self.nowPlayingSleep)
        self.nowPlayingVideoState.bind(video: self.nowPlayingVideo)
        self.nowPlayingAutomixState.bind(automix: self.nowPlayingAutomix)
        self.nowPlayingLyricsState.bind(lyrics: self.nowPlayingLyrics)
        self.nowPlayingQueueState.bind(queue: self.nowPlayingQueue)
        self.nowPlayingArtworkState.bind(artwork: self.nowPlayingArtwork)
        self.nowPlayingCanvasState.bind(canvas: self.nowPlayingCanvas)
        self.nowPlayingBackgroundState.bind(background: self.nowPlayingBackground)
        self.nowPlayingShareState.bind(share: self.nowPlayingShare)
        self.nowPlayingActionState.bind(actions: self.nowPlayingActions)
        self.nowPlayingHistoryState.bind(history: self.nowPlayingHistory)
        self.nowPlayingQualityState.bind(quality: self.nowPlayingQuality)
        self.nowPlayingTransitionState.bind(transitions: self.nowPlayingTransitions)
        self.nowPlayingPartyState.bind(party: self.nowPlayingParty)
        self.nowPlayingFavoritesState.bind(favorites: self.nowPlayingFavorites)
        self.nowPlayingSleepTimerState.bind(sleepTimer: self.nowPlayingSleepTimer)
        self.nowPlayingCoverState.bind(cover: self.nowPlayingCover)
        self.nowPlayingVideoSurfaceState.bind(videoSurface: self.nowPlayingVideoSurface)
        self.nowPlayingAutomixCapsuleState.bind(capsule: self.nowPlayingAutomixCapsule)
        self.nowPlayingLyricsPanelState.bind(lyricsPanel: self.nowPlayingLyricsPanel)
        self.nowPlayingQueuePanelState.bind(queuePanel: self.nowPlayingQueuePanel)
        self.nowPlayingArtworkFrameState.bind(artworkFrame: self.nowPlayingArtworkFrame)
        self.nowPlayingLayoutMetricsState.bind(layoutMetrics: self.nowPlayingLayoutMetrics)
        self.nowPlayingSafeAreaState.bind(safeArea: self.nowPlayingSafeArea)
        self.nowPlayingGestureStateObject.bind(state: self.nowPlayingGestureState)
        self.nowPlayingPresentationStateObject.bind(state: self.nowPlayingPresentationState)
        self.nowPlayingPaneStateObject.bind(state: self.nowPlayingPaneState)
        self.nowPlayingControlsStateObject.bind(state: self.nowPlayingControlsState)
        self.nowPlayingScrubStateObject.bind(state: self.nowPlayingScrubState)
        self.nowPlayingVolumeStateObject.bind(state: self.nowPlayingVolumeState)
        self.nowPlayingSleepStateObject.bind(state: self.nowPlayingSleepState)
        self.nowPlayingVideoStateObject.bind(state: self.nowPlayingVideoState)
        self.nowPlayingAutomixStateObject.bind(state: self.nowPlayingAutomixState)
        self.nowPlayingLyricsStateObject.bind(state: self.nowPlayingLyricsState)
        self.nowPlayingQueueStateObject.bind(state: self.nowPlayingQueueState)
        self.nowPlayingArtworkStateObject.bind(state: self.nowPlayingArtworkState)
        self.nowPlayingCanvasStateObject.bind(state: self.nowPlayingCanvasState)
        self.nowPlayingBackgroundStateObject.bind(state: self.nowPlayingBackgroundState)
        self.nowPlayingShareStateObject.bind(state: self.nowPlayingShareState)
        self.nowPlayingActionStateObject.bind(state: self.nowPlayingActionState)
        self.nowPlayingHistoryStateObject.bind(state: self.nowPlayingHistoryState)
        self.nowPlayingQualityStateObject.bind(state: self.nowPlayingQualityState)
        self.nowPlayingTransitionStateObject.bind(state: self.nowPlayingTransitionState)
        self.nowPlayingPartyStateObject.bind(state: self.nowPlayingPartyState)
        self.nowPlayingFavoritesStateObject.bind(state: self.nowPlayingFavoritesState)
        self.nowPlayingSleepTimerStateObject.bind(state: self.nowPlayingSleepTimerState)
        self.nowPlayingCoverStateObject.bind(state: self.nowPlayingCoverState)
        self.nowPlayingVideoSurfaceStateObject.bind(state: self.nowPlayingVideoSurfaceState)
        self.nowPlayingAutomixCapsuleStateObject.bind(state: self.nowPlayingAutomixCapsuleState)
        self.nowPlayingLyricsPanelStateObject.bind(state: self.nowPlayingLyricsPanelState)
        self.nowPlayingQueuePanelStateObject.bind(state: self.nowPlayingQueuePanelState)
        self.nowPlayingArtworkFrameStateObject.bind(state: self.nowPlayingArtworkFrameState)
        self.nowPlayingLayoutMetricsStateObject.bind(state: self.nowPlayingLayoutMetricsState)
        self.nowPlayingSafeAreaStateObject.bind(state: self.nowPlayingSafeAreaState)

        Self.current = self
        restoreLastSession()
        startKaraokeProgressObserver()
    }

    private func startKaraokeProgressObserver() {
        if let observer = karaokeProgressObserver {
            Task { await karaokeModel.removeProgressObserver(observer) }
        }
        karaokeProgressObserver = await karaokeModel.observeProgress { [weak self] value in
            Task { @MainActor in self?.karaokeDownloadProgress = value }
        }
    }

    func downloadKaraokeModel() async throws {
        guard karaokeDownloadTask == nil else { return }
        guard !karaokeModel.isInstalled else {
            karaokeDownloadError = nil
            karaokeDownloadProgress = 1
            return
        }
        karaokeDownloadError = nil
        karaokeDownloadProgress = 0
        if let observer = karaokeProgressObserver {
            await karaokeModel.removeProgressObserver(observer)
        }
        karaokeProgressObserver = await karaokeModel.observeProgress { [weak self] value in
            Task { @MainActor in self?.karaokeDownloadProgress = value }
        }
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                try await karaokeModel.prepare()
                karaokeDownloadProgress = 1
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                karaokeDownloadError = L10n.karaokeDownloadFailed
                throw error
            }
        }
        karaokeDownloadTask = task
        defer {
            karaokeDownloadTask = nil
            if let observer = karaokeProgressObserver {
                Task { await karaokeModel.removeProgressObserver(observer) }
                karaokeProgressObserver = nil
            }
        }
        try await task.value
    }

    func startKaraoke(mix: KaraokeMix) -> Bool {
        player.startKaraoke(mix: mix)
    }

    func stopKaraoke() {
        player.stopKaraoke()
    }

    private func handleCurrentChange(_ item: PlayableItem?) {
        guard let item else { return }
        if player.currentSong?.id != item.song.id {
            player.load(item, playWhenReady: item.playWhenReady, startPosition: item.startPosition)
        }
        lyrics.load(song: item.song)
        if item.song.isVideo {
            player.video.preheat(videoId: item.song.videoId)
        }
    }

    private func restoreLastSession() {
        guard settings.restoreLastSession, let snapshot = settings.lastPlaybackSnapshot else { return }
        let song = Song(
            id: snapshot.songId,
            title: snapshot.title,
            artistNames: snapshot.artistNames,
            album: snapshot.album,
            durationMs: snapshot.durationMs,
            artworkURL: snapshot.artworkURL,
            sourceURL: snapshot.sourceURL,
            videoId: snapshot.videoId,
            sourceId: snapshot.sourceId,
            isVideo: snapshot.isVideo,
            isVideoOrigin: snapshot.isVideoOrigin
        )
        let item = PlayableItem(
            id: snapshot.itemId,
            song: song,
            sourceId: snapshot.sourceId,
            sourceLabel: snapshot.sourceLabel,
            stream: nil,
            startPosition: snapshot.positionMs / 1000,
            playWhenReady: false,
            playingFrom: snapshot.playingFrom
        )
        queue.restore(item: item, positionMs: snapshot.positionMs, playWhenReady: false)
    }
}
