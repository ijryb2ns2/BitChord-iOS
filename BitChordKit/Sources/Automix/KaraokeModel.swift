// Installs the verified SCNet weights on demand and runs one spectral segment at a time.
import AutomixAnalyzer
import CryptoKit
import Foundation
import os

/// Never call from the render callback. Prepare only after the listener requests Karaoke.
public actor KaraokeModel {
    public enum Failure: Error {
        case missingSource, invalidResponse, corruptWeights, unavailable, invalidSpectrum, inference
        case downloadFailed(Error)
    }

    public static let byteCount = 26_844_182
    public static let bins = 2049
    public static let frames = 338
    public static let inputCount = 4 * bins * frames
    private static let filename = "stems_scnet_q8.onnx"
    private static let digest = "2b7ea1b451dc18a4c51d25ffbd4e4b3d4570bd9a1798425ba421f05b29abede5"
    private static let logger = Logger(subsystem: "com.music.bitchord", category: "Karaoke")
    public static var modelRevision: String { digest }
    private let source: URL?
    private nonisolated let directory: URL
    public nonisolated var isInstalled: Bool {
        FileManager.default.fileExists(atPath: directory.appending(path: Self.filename).path)
    }
    private var session: AutomixModelSession?
    private var loading: Task<AutomixModelSession, Error>?
    private var generation = 0
    private var progressObservers: [UUID: @Sendable (Double) -> Void] = [:]

    public init(source: URL?, directory: URL = URL.applicationSupportDirectory.appending(path: "Karaoke")) {
        self.source = source
        self.directory = directory
    }

    public var isReady: Bool { session != nil }
    public var isPreparing: Bool { loading != nil }

    @discardableResult
    public func observeProgress(_ handler: @escaping @Sendable (Double) -> Void) -> UUID {
        let id = UUID()
        progressObservers[id] = handler
        return id
    }

    public func removeProgressObserver(_ id: UUID) {
        progressObservers[id] = nil
    }

    private func reportProgress(_ value: Double) {
        for handler in progressObservers.values { handler(value) }
    }

    nonisolated private func scheduleProgress(_ value: Double) {
        Task { [weak self] in
            await self?.reportProgress(value)
        }
    }

    /// Concurrent requests share a download and graph. A failed request can be retried.
    public func prepare() async throws {
        guard session == nil else { return }
        let ticket = generation
        let work = loading ?? Task(priority: .utility) { [source, directory, weak self] in
            do {
                let url = try await Self.install(source: source, directory: directory) { [weak self] value in
                    self?.scheduleProgress(value)
                }
                try Task.checkCancellation()
                await self?.reportProgress(1)
                let model = AutomixModelSession(modelURL: url, threads: { 2 })
                guard model.isAvailable else { throw Failure.unavailable }
                return model
            } catch {
                if !Task.isCancelled {
                    Self.logger.error("Model preparation failed: \(error.localizedDescription)")
                }
                throw error
            }
        }
        loading = work
        do {
            let model = try await work.value
            guard ticket == generation else { throw CancellationError() }
            session = model
            loading = nil
        } catch {
            if ticket == generation {
                generation += 1
                loading = nil
            }
            throw error
        }
    }

    /// Normalized [left real, left imaginary, right real, right imaginary] planes.
    /// The result has four groups of the same shape, in drums, bass, other, vocals order.
    public func infer(spectrum: [Float]) throws -> [Float] {
        guard let session else { throw Failure.unavailable }
        guard spectrum.count == Self.inputCount else { throw Failure.invalidSpectrum }
        let result: [Float]? = session.run(shape: [1, 4, Self.bins, Self.frames]) { buffer in
            _ = buffer.initialize(from: spectrum)
        } read: { outputs, _ in
            guard let output = outputs.first, output.count == 4 * Self.inputCount else { return nil }
            return Array(output)
        }
        guard let result else { throw Failure.inference }
        return result
    }

    /// Disabling Karaoke drops the graph and stops any pending download, keeping verified weights.
    public func release() {
        generation += 1
        loading?.cancel()
        loading = nil
        session?.release()
        session = nil
    }

    /// Only discard the downloaded weights after a failed device benchmark.
    public func discardWeights() {
        release()
        let file = directory.appending(path: Self.filename)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            try FileManager.default.removeItem(at: file)
        } catch {
            Self.logger.error("Could not remove Karaoke weights: \(error.localizedDescription)")
        }
    }

    private static func install(source: URL?, directory: URL,
                                progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let destination = directory.appending(path: filename)
        if verified(destination) {
            progress(1)
            return destination
        }
        guard let source, source.scheme == "https", source.host != nil else { throw Failure.missingSource }
        do {
            let delegate = DownloadProgressDelegate { received, expected in
                guard expected > 0 else { return }
                progress(min(0.99, Double(received) / Double(expected)))
            }
            let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
            let (temporary, response) = try await session.download(from: source)
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  http.url?.scheme == "https" else { throw Failure.invalidResponse }
            try Task.checkCancellation()
            progress(0.99)
            guard verified(temporary) else { throw Failure.corruptWeights }
            var folder = directory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try folder.setResourceValues(flags)
            try Task.checkCancellation()
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: destination)
            }
            return destination
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if !Task.isCancelled { logger.error("SCNet installation failed: \(error.localizedDescription)") }
            if let failure = error as? Failure { throw failure }
            throw Failure.downloadFailed(error)
        }
    }

    private static func verified(_ file: URL) -> Bool {
        guard (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) == byteCount,
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == digest
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Int64, Int64) -> Void

    init(onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                   didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                   totalBytesExpectedToWrite: Int64) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                   didFinishDownloadingTo location: URL) {
        // The async download API owns the temporary file and moves it after this
        // callback returns. Keep this implementation empty so the delegate can
        // satisfy URLSessionDownloadDelegate without consuming that file.
    }
}

extension KaraokeModel {
    public static let segmentSeconds = 343_980.0 / 44_100

    /// Decode only the playing rendition. All resampling, inference and packing happen
    /// off the audio tap. Pack directly from ORT's borrowed output to avoid a 44 MB copy.
    public func separate(file: URL, from start: Double) async throws -> KaraokeWindow {
        guard file.isFileURL else { throw Failure.missingSource }
        do {
            try Task.checkCancellation()
            guard let pcm = await AutomixAudioDecoder.decodeStereo(file, from: start, to: start + Self.segmentSeconds),
                  pcm.startSeconds.isFinite else { throw Failure.missingSource }
            try Task.checkCancellation()
            guard let left = AutomixResampler.resample(pcm.left, from: pcm.sampleRate, to: 44_100),
                  let right = AutomixResampler.resample(pcm.right, from: pcm.sampleRate, to: 44_100),
                  let session else { throw Failure.unavailable }
            let count = min(343_980, left.count, right.count)
            guard count > 0 else { throw Failure.missingSource }
            let frames = (count + 1023) / 1024
            var mean: Float = 0, sigma: Float = 0
            var valid = false
            let window: KaraokeWindow? = session.run(shape: [1, 4, Self.bins, Self.frames]) { input in
                valid = bc_stem_input(left, right, Int32(count), input.baseAddress, &mean, &sigma)
            } read: { outputs, _ in
                guard valid, !Task.isCancelled, let output = outputs.first,
                      output.count == 4 * Self.inputCount else { return Optional<KaraokeWindow>.none }
                var bytes = [UInt8](repeating: 0, count: frames * 2 * Self.bins * 4)
                guard bc_stem_shares(output.baseAddress, mean, sigma, Int32(frames), &bytes) else {
                    return Optional<KaraokeWindow>.none
                }
                return KaraokeWindow(start: pcm.startSeconds, frames: frames, shares: bytes)
            }
            try Task.checkCancellation()
            guard let window else { throw Failure.inference }
            return window
        } catch {
            if !Task.isCancelled { Self.logger.error("Stem analysis failed: \(error.localizedDescription)") }
            throw error
        }
    }
}
