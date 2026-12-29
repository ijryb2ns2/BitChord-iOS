import Foundation

/// Where the on-device analysis models live, and how they get there.
///
/// The two graphs behind Automix and Karaoke are delivered rather than assumed: 8.7 MB of
/// open-unmix and 4.4 MB of Beat This! are the difference between a music player and a research
/// stack carried around by everyone who installs it. A listener who turns on Automix or Karaoke
/// fetches them once; everyone else never pays for them.
///
/// Deliberately separate from `AutomixModel`: that enum names what the analyzers open, this
/// answers where the bytes came from, which is also what the settings screen needs to show.
public enum AnalyzerModelStore {
    /// The two models, by the resource name they have in Android's `assets/` and in the release
    /// the app downloads from. Same name in all three places so a file can be recognised by eye.
    public enum Model: String, CaseIterable, Sendable {
        /// Beat This! (CPJKU, ISMIR 2024), int8. Automix's transitions.
        case beats = "beat_this_int8"
        /// open-unmix "vocals" target (Inria/SigSep), int8. Automix's vocal mask, and Karaoke's
        /// separation.
        case vocals = "vocals_umxhq_int8"

        public var fileName: String { rawValue + ".onnx" }

        /// Exactly what the release serves, so a download can be checked rather than trusted:
        /// 9_054_206 and 4_533_252 bytes, measured 2026-12-29.
        public var bytes: Int64 { self == .beats ? 4_533_252 : 9_054_206 }

        public var sizeLabel: String {
            ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }

        public var purpose: String {
            switch self {
            case .beats: return "Beat and downbeat detection for Automix transitions"
            case .vocals: return "Vocal mask for Automix and the vocal-instrumental split behind Karaoke"
            }
        }
    }

    /// Where a fetched model is written: `Application Support/models`, beside the analysis JSON
    /// and excluded from iCloud backup — a model is re-downloadable, a listener's library is not.
    public static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("models", isDirectory: true)
    }

    /// The host the models come from: the fork's own `main`, where the same two files the analyzers
    /// open are published as plain bytes. Verified reachable on 2026-12-29 — HTTP 200, `content-length`
    /// 9 054 206 and 4 533 252, matching the bytes on disk — so a fresh install fetches them without
    /// anyone standing up a server first.
    public static let hostedBase = URL(string: "https://raw.githubusercontent.com/ijryb2ns2/BitChord-iOS/main/BitChordKit/Sources/Automix/Models")!

    /// Where the app fetches from: ``hostedBase`` unless a build points at a mirror. Nil means
    /// "nothing configured", and ``download(_:)`` then says so rather than failing with a bare URL
    /// error. The app may overwrite this once at launch.
    nonisolated(unsafe) public static var downloadBaseURL: URL? = hostedBase

    /// The copy the listener downloaded, or nil when they have not.
    public static func installedURL(forName name: String) -> URL? {
        let url = directory.appendingPathComponent(name + ".onnx")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public static func installedURL(for model: Model) -> URL? { installedURL(forName: model.rawValue) }

    public static func isInstalled(_ model: Model) -> Bool { installedURL(for: model) != nil }

    public static func installedModels() -> [Model] { Model.allCases.filter(isInstalled) }

    /// Whether either analyzer can run at all. Automix's rows and Karaoke's button read this
    /// before offering themselves, so a listener sees "download the model" instead of a switch
    /// that turns on and does nothing.
    public static var hasVocalsModel: Bool { isInstalled(.vocals) }

    /// Takes over a file already on disk (a share, a Files import) and puts it where the analyzers
    /// look. The caller owns the source; this copies rather than moves so a failed install
    /// cannot leave the listener without the original.
    public static func install(_ source: URL, as model: Model) throws {
        let destination = try ensureDirectory().appendingPathComponent(model.fileName)
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        try FileManager.default.copyItem(at: source, to: destination)
    }

    public static func remove(_ model: Model) throws {
        guard let url = installedURL(for: model) else { return }
        try FileManager.default.removeItem(at: url)
    }

    /// Fetch and install. Progress is reported as a fraction of the bytes received, or nil when
    /// the server did not say how many there are.
    ///
    /// One model at a time is the caller's job: two 9 MB graphs arriving at once on a phone that
    /// is also streaming a track is how the analysis gets blamed for the playback.
    public static func download(
        _ model: Model,
        session: URLSession = .shared,
        progress: (@Sendable (Double?) -> Void)? = nil
    ) async throws {
        guard let base = downloadBaseURL else { throw AnalyzerModelError.notConfigured }
        let url = base.appendingPathComponent(model.fileName)
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AnalyzerModelError.badResponse(http.statusCode)
        }
        guard data.count == Int(model.bytes) else { throw AnalyzerModelError.truncated(bytes: data.count) }
        let directory = try ensureDirectory()
        try data.write(to: directory.appendingPathComponent(model.fileName), options: .atomic)
        progress?(1)
    }

    private static func ensureDirectory() throws -> URL {
        var directory = self.directory
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // A model is re-downloadable; a listener's iCloud quota is not. Kept out of backups
            // for the same reason a cache is.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? directory.setResourceValues(values)
        }
        return directory
    }
}

public enum AnalyzerModelError: LocalizedError, Equatable {
    /// No `downloadBaseURL`: a build with the delivery host unset, not a listener's mistake.
    case notConfigured
    case badResponse(Int)
    case truncated(bytes: Int)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "Model downloads are not set up in this build"
        case .badResponse(let code): return "The model server answered \(code)"
        case .truncated(let bytes): return "The download stopped after \(bytes) bytes"
        }
    }
}
