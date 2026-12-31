import BitChordCore
import StreamResolution
import XCTest
@testable import BitChord

@MainActor
final class VideoPlaybackCoordinatorTests: XCTestCase {
    func testFailedResolutionDoesNotCreatePictureLayer() async throws {
        let resolver = FailingVideoStreamResolver()
        let coordinator = VideoPlaybackCoordinator(resolver: resolver)
        let song = Song(
            videoId: "video-1",
            title: "Video",
            artist: "Artist",
            albumName: "Album",
            isVideo: true,
            isVideoOrigin: true
        )

        coordinator.play(song: song, position: 0, isPlaying: true)
        try await waitUntil { coordinator.state == .unavailable("resolution failed") }

        XCTAssertNil(coordinator.layer)
        XCTAssertNil(coordinator.currentVideoId)
        XCTAssertEqual(coordinator.state, .unavailable("resolution failed"))
    }

    func testFailedVideoDoesNotResolveAgainOnRepeatedSync() async throws {
        let resolver = FailingVideoStreamResolver()
        let coordinator = VideoPlaybackCoordinator(resolver: resolver)
        let song = Song(
            videoId: "video-1",
            title: "Video",
            artist: "Artist",
            albumName: "Album",
            isVideo: true,
            isVideoOrigin: true
        )

        coordinator.play(song: song, position: 0, isPlaying: true)
        try await waitUntil { coordinator.state == .unavailable("resolution failed") }
        coordinator.play(song: song, position: 12, isPlaying: true)

        XCTAssertEqual(resolver.callCount, 1)
        XCTAssertNil(coordinator.layer)
        XCTAssertEqual(coordinator.state, .unavailable("resolution failed"))
    }

    func testFailedIncomingResolutionReportsFailureAndClearsLayer() async throws {
        let resolver = FailingVideoStreamResolver()
        let coordinator = VideoPlaybackCoordinator(resolver: resolver)
        let incoming = PlayableItem(
            song: Song(
                videoId: "incoming-1",
                title: "Next Video",
                artist: "Artist",
                albumName: "Album",
                isVideo: true,
                isVideoOrigin: true
            ),
            source: .stream { throw NSError(domain: "test", code: 1) }
        )
        var failedId: String?
        coordinator.onIncomingVideoFailed = { videoId, _ in failedId = videoId }

        coordinator.prepareTransition(incoming: incoming, cue: 0, isPlaying: true)
        try await waitUntil { failedId == "incoming-1" }

        XCTAssertNil(coordinator.incomingVideoId)
        XCTAssertNil(coordinator.incomingLayer)
    }

    func testPreheatResolvesWithoutCreatingPicture() async throws {
        let resolver = RecordingVideoStreamResolver()
        let coordinator = VideoPlaybackCoordinator(resolver: resolver)

        coordinator.preheat(videoId: "video-1")
        try await waitUntil { resolver.callCount == 1 }

        XCTAssertNil(coordinator.layer)
        XCTAssertNil(coordinator.currentVideoId)
        XCTAssertEqual(coordinator.state, .idle)

        coordinator.preheat(videoId: "video-1")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(resolver.callCount, 1)
    }

    func testPreheatCancellationStopsTheUpcomingRequest() async throws {
        let resolver = BlockingVideoStreamResolver()
        let coordinator = VideoPlaybackCoordinator(resolver: resolver)

        coordinator.preheat(videoId: "video-1")
        try await waitUntil { resolver.started == 1 }
        coordinator.cancelPreheat()
        resolver.release()

        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(coordinator.layer)
        XCTAssertEqual(coordinator.state, .idle)
    }

    func testNonVideoSongStopsExistingPicture() async throws {
        let resolver = FailingVideoStreamResolver()
        let coordinator = VideoPlaybackCoordinator(resolver: resolver)
        let video = Song(
            videoId: "video-1",
            title: "Video",
            artist: "Artist",
            albumName: "Album",
            isVideo: true,
            isVideoOrigin: true
        )
        let audio = Song(
            videoId: "audio-1",
            title: "Audio",
            artist: "Artist",
            albumName: "Album",
            isVideo: false,
            isVideoOrigin: false
        )

        coordinator.play(song: video, position: 0, isPlaying: true)
        try await waitUntil { coordinator.state == .unavailable("resolution failed") }

        coordinator.play(song: audio, position: 0, isPlaying: true)

        XCTAssertEqual(coordinator.state, .idle)
        XCTAssertNil(coordinator.layer)
        XCTAssertNil(coordinator.currentVideoId)
    }

    private func waitUntil(timeout: TimeInterval = 2, condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out waiting for coordinator state")
    }
}

private final class FailingVideoStreamResolver: VideoStreamResolving {
    private(set) var callCount = 0

    func resolveVideoStream(_ videoId: String, maxHeight: Int) async throws -> ResolvedVideoStream {
        callCount += 1
        throw NSError(domain: "VideoPlaybackCoordinatorTests", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "resolution failed"
        ])
    }
}

private final class RecordingVideoStreamResolver: VideoStreamResolving {
    private(set) var callCount = 0

    func resolveVideoStream(_ videoId: String, maxHeight: Int) async throws -> ResolvedVideoStream {
        callCount += 1
        return ResolvedVideoStream(
            videoId: videoId,
            url: URL(string: "https://example.com/video.mp4")!,
            itag: 137,
            mimeType: "video/mp4",
            width: 1920,
            height: 1080,
            clientName: "test",
            profileId: "test",
            mediaHeaders: [:]
        )
    }
}

private final class BlockingVideoStreamResolver: VideoStreamResolving {
    private(set) var started = 0
    private var continuation: CheckedContinuation<ResolvedVideoStream, Error>?

    func resolveVideoStream(_ videoId: String, maxHeight: Int) async throws -> ResolvedVideoStream {
        started += 1
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }

    func release() {
        continuation?.resume(throwing: CancellationError())
        continuation = nil
    }
}
