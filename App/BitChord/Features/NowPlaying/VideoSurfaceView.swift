import SwiftUI
import AVKit

/// Shows the separate music-video picture layer behind the existing player chrome.
///
/// This is intentionally a background surface only: the original artwork, title, scrubber,
/// controls and lyrics keep their current layout and z-order.
struct VideoSurfaceView: UIViewRepresentable {
    let coordinator: VideoPlaybackCoordinator

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        view.clipsToBounds = true
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let existing = uiView.layer.sublayers?.compactMap { $0 as? AVPlayerLayer } ?? []
        for layer in existing where layer !== coordinator.layer && layer !== coordinator.incomingLayer {
            layer.removeFromSuperlayer()
        }

        if let layer = coordinator.layer {
            if layer.superlayer !== uiView.layer {
                uiView.layer.addSublayer(layer)
            }
            layer.videoGravity = .resizeAspectFill
            layer.backgroundColor = UIColor.black.cgColor
            layer.frame = uiView.bounds
            layer.opacity = 1
        }

        if let incomingLayer = coordinator.incomingLayer {
            if incomingLayer.superlayer !== uiView.layer {
                uiView.layer.addSublayer(incomingLayer)
            }
            incomingLayer.videoGravity = .resizeAspectFill
            incomingLayer.backgroundColor = UIColor.black.cgColor
            incomingLayer.frame = uiView.bounds
            incomingLayer.opacity = Float(coordinator.transitionProgress)
        }
    }
}
