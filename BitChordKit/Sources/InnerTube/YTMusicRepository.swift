import Foundation
import BitChordCore

// Ports data/YtMusicRepository.kt.

/// Finds a track's other version — the catalogue audio release or the music video.
public final class YTMusicRepository: Sendable {
    private let client: InnerTubeClient
    private let caches: VersionCacheStore
    private let accountManager: YouTubeAccountManager?

    public init(
        client: InnerTubeClient,
        caches: VersionCacheStore = VersionCacheStore(),
        accountManager: YouTubeAccountManager? = nil
    ) {
        self.client = client
        self.caches = caches
        self.accountManager = accountManager
    }

    public func search(
        query: String,
        filter: SearchFilter = .all,
        limit: Int = 20
    ) async throws -> [SearchResult] {
        let response = try await client.search(query: query, filter: filter)
        return InnerTubeParser.parseSearch(response, filter: filter, limit: limit)
    }

    public func searchPage(
        query: String,
        filter: SearchFilter = .all,
        continuation: String?
    ) async throws -> SearchPage {
        let response = try await client.search(query: query, filter: filter, continuation: continuation)
        return InnerTubeParser.parseSearchPage(response, filter: filter)
    }
}
