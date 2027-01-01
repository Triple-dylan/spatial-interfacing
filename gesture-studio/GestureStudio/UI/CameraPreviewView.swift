import AVFoundation
import SwiftUI

/// Hosts AVCaptureVideoPreviewLayer at full brightness (never dimmed).
struct CameraPreviewView: NSViewRepresentable {
    var previewLayer: AVCaptureVideoPreviewLayer?

    func makeNSView(context: Context) -> PreviewHostView {
        let view = PreviewHostView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        if let previewLayer {
            previewLayer.frame = view.bounds
            previewLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            previewLayer.videoGravity = .resizeAspectFill
            view.layer?.addSublayer(previewLayer)
            view.previewLayer = previewLayer
        }
        return view
    }

    func updateNSView(_ nsView: PreviewHostView, context: Context) {
        if let previewLayer, nsView.previewLayer !== previewLayer {
            nsView.previewLayer?.removeFromSuperlayer()
            previewLayer.frame = nsView.bounds
            previewLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            previewLayer.videoGravity = .resizeAspectFill
            nsView.layer?.addSublayer(previewLayer)
            nsView.previewLayer = previewLayer
        }
        nsView.previewLayer?.frame = nsView.bounds
    }
}

final class PreviewHostView: NSView {
    var previewLayer: AVCaptureVideoPreviewLayer?

    override func layout() {
        super.layout()
        previewLayer?.frame = bounds
    }
}
