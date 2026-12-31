import Foundation
import Observation

@Observable
final class AppModel {
    var karaokeDownloadProgress: Double?
    var karaokeDownloadError: String?
    @ObservationIgnored private var karaokeProgressObserver: UUID?
    @ObservationIgnored private var karaokeDownloadTask: Task<Void, Error>?
    @ObservationIgnored lazy var karaokeModel = KaraokeModel(source: nil)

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
}
