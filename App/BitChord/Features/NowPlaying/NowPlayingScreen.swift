import BitChordCore
import Canvas
import Playback
import ListenTogether
import Lyrics
import PlaybackPolicy
import PlaybackQueue
import SwiftUI

struct NowPlayingScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(NavigationRouter.self) private var router
    @Environment(ToastCenter.self) private var toast
    @Environment(SheetDismissal.self) private var dismiss
    @Environment(NowPlayingModel.self) private var model
    @Environment(NowPlayingPresentation.self) private var presentation
    @Environment(NowPlayingLayout.self) private var layout
    @Environment(NowPlayingMetrics.self) private var metrics
    @Environment(NowPlayingGestures.self) private var gestures
    @Environment(NowPlayingMotion.self) private var motion
    @Environment(NowPlayingChrome.self) private var chrome
    @Environment(NowPlayingArtwork.self) private var artwork
    @Environment(NowPlayingQueue.self) private var queueModel
    @Environment(NowPlayingLyrics.self) private var lyricsModel
    @Environment(NowPlayingAudio.self) private var audioModel
    @Environment(NowPlayingVideo.self) private var videoModel
    @Environment(NowPlayingAutomix.self) private var automixModel
    @Environment(NowPlayingParty.self) private var partyModel
    @Environment(NowPlayingSleep.self) private var sleepModel
    @Environment(NowPlayingQuality.self) private var qualityModel
    @Environment(NowPlayingTransitions.self) private var transitionModel
    @Environment(NowPlayingShare.self) private var shareModel
    @Environment(NowPlayingScrubber.self) private var scrubModel
    @Environment(NowPlayingVolume.self) private var volumeModel
    @Environment(NowPlayingSleepTimer.self) private var sleepTimerModel
    @Environment(NowPlayingFavorites.self) private var favoritesModel
    @Environment(NowPlayingActions.self) private var actionsModel
    @Environment(NowPlayingHistory.self) private var historyModel
    @Environment(NowPlayingCover.self) private var coverModel
    @Environment(NowPlayingCanvas.self) private var canvasModel
    @Environment(NowPlayingBackground.self) private var backgroundModel
    @Environment(NowPlayingVideoSurface.self) private var videoSurfaceModel
    @Environment(NowPlayingAutomixCapsule.self) private var automixCapsuleModel
    @Environment(NowPlayingLyricsPanel.self) private var lyricsPanelModel
    @Environment(NowPlayingQueuePanel.self) private var queuePanelModel
    @Environment(NowPlayingArtworkFrame.self) private var artworkFrameModel
    @Environment(NowPlayingLayoutMetrics.self) private var layoutMetrics
    @Environment(NowPlayingSafeArea.self) private var safeAreaModel
    @Environment(NowPlayingGestureState.self) private var gestureState
    @Environment(NowPlayingPresentationState.self) private var presentationState
    @Environment(NowPlayingPaneState.self) private var paneState
    @Environment(NowPlayingControlsState.self) private var controlsState
    @Environment(NowPlayingScrubState.self) private var scrubState
    @Environment(NowPlayingVolumeState.self) private var volumeState
    @Environment(NowPlayingSleepState.self) private var sleepState
    @Environment(NowPlayingVideoState.self) private var videoState
    @Environment(NowPlayingAutomixState.self) private var automixState
    @Environment(NowPlayingLyricsState.self) private var lyricsState
    @Environment(NowPlayingQueueState.self) private var queueState
    @Environment(NowPlayingArtworkState.self) private var artworkState
    @Environment(NowPlayingCanvasState.self) private var canvasState
    @Environment(NowPlayingBackgroundState.self) private var backgroundState
    @Environment(NowPlayingShareState.self) private var shareState
    @Environment(NowPlayingActionState.self) private var actionState
    @Environment(NowPlayingHistoryState.self) private var historyState
    @Environment(NowPlayingQualityState.self) private var qualityState
    @Environment(NowPlayingTransitionState.self) private var transitionState
    @Environment(NowPlayingPartyState.self) private var partyState
    @Environment(NowPlayingFavoritesState.self) private var favoritesState
    @Environment(NowPlayingSleepTimerState.self) private var sleepTimerState
    @Environment(NowPlayingCoverState.self) private var coverState
    @Environment(NowPlayingVideoSurfaceState.self) private var videoSurfaceState
    @Environment(NowPlayingAutomixCapsuleState.self) private var automixCapsuleState
    @Environment(NowPlayingLyricsPanelState.self) private var lyricsPanelState
    @Environment(NowPlayingQueuePanelState.self) private var queuePanelState
    @Environment(NowPlayingArtworkFrameState.self) private var artworkFrameState
    @Environment(NowPlayingLayoutMetricsState.self) private var layoutMetricsState
    @Environment(NowPlayingSafeAreaState.self) private var safeAreaState
    @Environment(NowPlayingGestureStateObject.self) private var gestureStateObject
    @Environment(NowPlayingPresentationStateObject.self) private var presentationStateObject
    @Environment(NowPlayingPaneStateObject.self) private var paneStateObject
    @Environment(NowPlayingControlsStateObject.self) private var controlsStateObject
    @Environment(NowPlayingScrubStateObject.self) private var scrubStateObject
    @Environment(NowPlayingVolumeStateObject.self) private var volumeStateObject
    @Environment(NowPlayingSleepStateObject.self) private var sleepStateObject
    @Environment(NowPlayingVideoStateObject.self) private var videoStateObject
    @Environment(NowPlayingAutomixStateObject.self) private var automixStateObject
    @Environment(NowPlayingLyricsStateObject.self) private var lyricsStateObject
    @Environment(NowPlayingQueueStateObject.self) private var queueStateObject
    @Environment(NowPlayingArtworkStateObject.self) private var artworkStateObject
    @Environment(NowPlayingCanvasStateObject.self) private var canvasStateObject
    @Environment(NowPlayingBackgroundStateObject.self) private var backgroundStateObject
    @Environment(NowPlayingShareStateObject.self) private var shareStateObject
    @Environment(NowPlayingActionStateObject.self) private var actionStateObject
    @Environment(NowPlayingHistoryStateObject.self) private var historyStateObject
    @Environment(NowPlayingQualityStateObject.self) private var qualityStateObject
    @Environment(NowPlayingTransitionStateObject.self) private var transitionStateObject
    @Environment(NowPlayingPartyStateObject.self) private var partyStateObject
    @Environment(NowPlayingFavoritesStateObject.self) private var favoritesStateObject
    @Environment(NowPlayingSleepTimerStateObject.self) private var sleepTimerStateObject
    @Environment(NowPlayingCoverStateObject.self) private var coverStateObject
    @Environment(NowPlayingVideoSurfaceStateObject.self) private var videoSurfaceStateObject
    @Environment(NowPlayingAutomixCapsuleStateObject.self) private var automixCapsuleStateObject
    @Environment(NowPlayingLyricsPanelStateObject.self) private var lyricsPanelStateObject
    @Environment(NowPlayingQueuePanelStateObject.self) private var queuePanelStateObject
    @Environment(NowPlayingArtworkFrameStateObject.self) private var artworkFrameStateObject
    @Environment(NowPlayingLayoutMetricsStateObject.self) private var layoutMetricsStateObject
    @Environment(NowPlayingSafeAreaStateObject.self) private var safeAreaStateObject

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                backdrop(main: model.panes.pane == .main, seam: 0, videoReady: false)
                VStack {
                    Spacer()
                    Text("Now Playing")
                        .foregroundStyle(.white)
                }
            }
        }
    }
}
