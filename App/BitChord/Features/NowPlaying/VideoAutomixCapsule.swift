import SwiftUI

enum VideoAutomixStatus: Equatable {
    case idle
    case preparing
    case transitioning(progress: Double)
    case failed
}

extension VideoAutomixStatus {
    var isTransitioning: Bool {
        if case .transitioning = self { return true }
        return false
    }
}

struct VideoAutomixCapsule: View {
    let status: VideoAutomixStatus

    var body: some View {
        if let text = label {
            HStack(spacing: 8) {
                if status == .preparing || status.isTransitioning {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.82))
                }
                Text(text)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.black.opacity(0.42), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.14), lineWidth: 1))
            .shadow(color: .black.opacity(0.28), radius: 10, x: 0, y: 4)
            .accessibilityElement(children: .combine)
        }
    }

    private var label: String? {
        switch status {
        case .idle:
            return nil
        case .preparing:
            return "準備影片轉場"
        case .transitioning:
            return "影片轉場中"
        case .failed:
            return "影片無法載入，音訊繼續播放"
        }
    }
}
