import Foundation

/// Whether a track can be sung over, and where its instrumental lives once it has been.
///
/// The separation itself is a render pass, not a live effect: a three-minute song is millions of
/// samples of STFT work, and doing it inside the playback tap would trade a karaoke feature for
/// dropouts. So the shape here is "ask, wait, then play a file" — the state models that wait rather
/// than pretending it is instant.
public enum KaraokeState: Equatable, Sendable {
    /// The vocal model has not been downloaded, so nothing can be separated yet.
    case needsModel
    /// The render pass is running. `progress` is 0…1 over the track's duration.
    case separating(progress: Double)
    /// A cached instrumental is ready to play.
    case ready(URL)
    /// The pass ran and failed; the message is worth showing.
    case failed(String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

/// The cache of separated instrumentals, one file per track.
///
/// Keyed by videoId and kept beside the analysis JSON rather than in the song cache: a stem is
/// re-derivable from the track, so it is excluded from backups and can be cleared independently of
/// a listener's downloads.
public enum KaraokeStore {
    public static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("karaoke", isDirectory: true)
    }

    public static func stemURL(for videoId: String) -> URL {
        directory.appendingPathComponent(sanitized(videoId) + ".m4a")
    }

    public static func cachedStem(for videoId: String) -> URL? {
        let url = stemURL(for: videoId)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The state a caller should start from: a cached stem, or the model question, or neither.
    public static func initialState(for videoId: String) -> KaraokeState {
        if let url = cachedStem(for: videoId) { return .ready(url) }
        return AnalyzerModelStore.hasVocalsModel ? .separating(progress: 0) : .needsModel
    }

    public static func ensureDirectory() throws -> URL {
        var directory = self.directory
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? directory.setResourceValues(values)
        }
        return directory
    }

    public static func remove(for videoId: String) throws {
        let url = stemURL(for: videoId)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    /// Bytes held by the stem cache, for a settings row that offers to clear it.
    public static func bytesOnDisk() -> Int64 {
        let keys: [URLResourceKey] = [.fileSizeKey]
        guard let list = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return 0 }
        return list.reduce(0) { total, url in
            let size = (try? url.resourceValues(forKeys: Set(keys)).fileSize) ?? 0
            return total + Int64(size)
        }
    }

    /// How many finished stems are cached. A half-written `.partial` does not count: it is not
    /// playable, and the pass that makes it will rename it when it is.
    public static func separatedCount() -> Int {
        guard let list = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return 0 }
        return list.filter { $0.pathExtension == "m4a" }.count
    }

    public static func clear() throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }

    /// A videoId is already filename-safe, but a caller passing something else must not be able to
    /// write outside the directory.
    private static func sanitized(_ videoId: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return videoId.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }.joined()
    }
}
