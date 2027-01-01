import AppKit
import AVFoundation
import CoreMedia
import QuartzCore
import SwiftUI

/// Full-brightness `AVSampleBufferDisplayLayer` host for ffmpeg-decoded frames.
/// Mirrors with anchor `(0.5, 0.5)` + `scaleX = -1` so the image stays on-screen.
struct PixelBufferPreviewView: NSViewRepresentable {
    @ObservedObject var store: SampleBufferStore

    func makeNSView(context: Context) -> SampleBufferHostView {
        let view = SampleBufferHostView()
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: SampleBufferHostView, context: Context) {
        nsView.mirrored = store.mirrored
        nsView.applyMirrorLayout()
        if let sample = store.consumePendingSample() {
            nsView.enqueue(sample)
        }
    }
}

/// Holds the newest sample for the SwiftUI host. Depth-1: a new enqueue drops the unread one.
@MainActor
public final class SampleBufferStore: ObservableObject {
    @Published public private(set) var revision: UInt64 = 0
    public private(set) var mirrored = true

    private var pending: CMSampleBuffer?
    private var dropped: Int = 0

    public var droppedCount: Int { dropped }

    public func setMirrored(_ mirrored: Bool) {
        self.mirrored = mirrored
        revision &+= 1
    }

    public func enqueue(_ sample: CMSampleBuffer) {
        if pending != nil { dropped += 1 }
        pending = sample
        revision &+= 1
    }

    public func consumePendingSample() -> CMSampleBuffer? {
        let out = pending
        pending = nil
        return out
    }

    public func clear() {
        pending = nil
    }
}

/// Back-compat alias used by older call sites / docs.
public typealias PixelBufferStore = SampleBufferStore

final class SampleBufferHostView: NSView {
    var mirrored = true
    private let displayLayer = AVSampleBufferDisplayLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        displayLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(displayLayer)
        applyMirrorLayout()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func enqueue(_ sample: CMSampleBuffer) {
        if displayLayer.status == .failed {
            displayLayer.flushAndRemoveImage()
        }
        displayLayer.enqueue(sample)
    }

    override func layout() {
        super.layout()
        applyMirrorLayout()
    }

    func applyMirrorLayout() {
        let layout = MirrorGeometry.displayLayerLayout(viewBounds: bounds, mirrored: mirrored)
        // Avoid implicit animations shifting the layer during resize.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.bounds = layout.bounds
        displayLayer.anchorPoint = layout.anchorPoint
        displayLayer.position = layout.position
        displayLayer.setAffineTransform(layout.affineTransform)
        CATransaction.commit()
    }
}
