import BitChordCore
import Foundation

/// One stretch both cuts of a recording share, in the units YouTube states it: milliseconds from
/// the start of the cut asked about, and from the start of the other one.
public struct VersionSegment: Sendable, Equatable {
    public let fromStartMs: Int
    public let toStartMs: Int
    public let durationMs: Int

    public init(fromStartMs: Int, toStartMs: Int, durationMs: Int) {
        self.fromStartMs = fromStartMs
        self.toStartMs = toStartMs
        self.durationMs = durationMs
    }
}

/// YouTube's own alignment between a song and its music video (`VersionTimeMap.kt`).
///
/// A video has a spoken intro, a skit between verses, an outro the song does not; the map says
/// which stretches of the two are the same music, so a switch lands on the same moment without
/// having to listen to either cut. This is what the desktop and the phone seek with.
public struct VersionTimeMap: Sendable, Equatable {
    public let segments: [VersionSegment]

    public init(segments: [VersionSegment]) {
        self.segments = segments.sorted { $0.fromStartMs < $1.fromStartMs }
    }

    public var isEmpty: Bool { segments.isEmpty }

    /// Where `positionMs` in this cut falls in the other one. Inside a shared stretch it is exact;
    /// outside one (a video's spoken intro, a skit between verses) there is no matching moment, so
    /// it lands where the music picks up again, and past the last stretch at its end.
    public func map(_ positionMs: Int) -> Int {
        guard let first = segments.first, let last = segments.last else { return positionMs }
        if positionMs < first.fromStartMs { return first.toStartMs }
        for segment in segments {
            if positionMs < segment.fromStartMs { return segment.toStartMs }
            let into = positionMs - segment.fromStartMs
            if into < segment.durationMs { return segment.toStartMs + into }
        }
        return last.toStartMs + last.durationMs
    }

    /// The same pairing read from the other side.
    public func inverted() -> VersionTimeMap {
        VersionTimeMap(segments: segments.map {
            VersionSegment(fromStartMs: $0.toStartMs, toStartMs: $0.fromStartMs, durationMs: $0.durationMs)
        })
    }
}

/// What YouTube says about one `videoId`: which kind of cut it is, its paired other cut, and how the
/// two line up when it states that.
public struct VersionPairInfo: Sendable {
    /// Whether the cut asked about is the music video (else the catalogue song).
    public let isVideo: Bool
    /// YouTube's own other cut; nil when it pairs none.
    public let other: Song?
    /// `other`'s timeline in terms of the cut asked about, when YouTube states one.
    public let map: VersionTimeMap?

    public init(isVideo: Bool, other: Song?, map: VersionTimeMap?) {
        self.isVideo = isVideo
        self.other = other
        self.map = map
    }
}

/// The pairs already read, both ways round, so the second switch of a track is instant and its
/// reverse lands on the row it came from (`rememberPair` on the desktop).
final class VersionPairMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var held: [String: VersionPairInfo] = [:]
    private var order: [String] = []
    private let limit = 400

    func value(for videoId: String) -> VersionPairInfo? {
        lock.lock()
        defer { lock.unlock() }
        return held[videoId]
    }

    func hold(_ info: VersionPairInfo, for videoId: String, askedAbout: Song) {
        lock.lock()
        defer { lock.unlock() }
        held[videoId] = info
        order.append(videoId)
        if let other = info.other, !other.videoId.isEmpty {
            held[other.videoId] = VersionPairInfo(isVideo: !info.isVideo, other: askedAbout, map: info.map?.inverted())
            order.append(other.videoId)
        }
        while order.count > limit, let oldest = order.first {
            order.removeFirst()
            held.removeValue(forKey: oldest)
        }
    }
}
