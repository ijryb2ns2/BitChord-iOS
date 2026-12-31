// Installs the verified SCNet weights on demand and runs one spectral segment at a time.
import Foundation
import AutomixAnalyzer
import os

public actor KaraokeModel {
    public static let modelRevision = "scnet-2026-01-18"
    public static let segmentSeconds = 8.0
    public static let overlapSeconds = 1.0
    public static let sampleRate = 44_100

    public enum Failure: Error, Equatable {
        case missingSource
        case downloadFailed
        case unavailable
        case cancelled
    }

    private let source: URL?
    private let directory: URL
    private var session: AutomixModelSession?
    private var loading: Task<AutomixModelSession, Error>?
    private var generation = 0
    private var progressObservers: [UUID: @Sendable (Double) -> Void] = [:]

    public init(source: URL?, directory: URL? = nil) {
        self.source = source
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Karaoke", isDirectory: true)
    }

    public var isInstalled: Bool {
        FileManager.default.fileExists(atPath: modelURL.path)
    }

    public var modelURL: URL {
        directory.appendingPathComponent("scnet.onnx")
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
        defer { if loading === work { loading = nil } }
        let model = try await work.value
        guard ticket == generation else { throw Failure.cancelled }
        session = model
    }

    public func cancel() {
        generation += 1
        loading?.cancel()
        loading = nil
    }

    public func separate(left: [Float], right: [Float]) async throws -> KaraokeStems {
        guard let session else { throw Failure.unavailable }
        try Task.checkCancellation()
        return try session.separate(left: left, right: right)
    }

    private static let logger = Logger(subsystem: "com.music.bitchord", category: "KaraokeModel")

    private static func install(source: URL?, directory: URL, progress: @escaping (Double) -> Void) async throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("scnet.onnx")
        if FileManager.default.fileExists(atPath: destination.path) {
            progress(1)
            return destination
        }
        guard let source else { throw Failure.missingSource }
        let temporary = directory.appendingPathComponent("scnet.onnx.download")
        let download: URLSessionDownloadTask
        do {
            download = URLSession.shared.downloadTask(with: source) { url, response, error in
                if let error { return continuation.resume(throwing: error) }
                guard let url, let response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
                    return continuation.resume(throwing: Failure.downloadFailed)
                }
                do {
                    try? FileManager.default.removeItem(at: temporary)
                    try FileManager.default.moveItem(at: url, to: temporary)
                    continuation.resume(returning: temporary)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        } catch {
            throw error
        }
        let delegate = ProgressDelegate(progress: progress)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        download.resume()
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.continuation = continuation
            }
        } onCancel: {
            download.cancel()
        }
        try FileManager.default.moveItem(at: result, to: destination)
        progress(1)
        return destination
    }
}

private final class ProgressDelegate: NSObject, URLSessionDownloadDelegate {
    var continuation: CheckedContinuation<URL, Error>?
    private let progress: (Double) -> Void

    init(progress: @escaping (Double) -> Void) {
        self.progress = progress
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            continuation?.resume(throwing: error)
            continuation = nil
        }
    }
}
