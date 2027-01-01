import AppKit
import CoreVideo
import QuartzCore
import SwiftUI

/// Full-brightness CALayer host for ffmpeg-decoded BGRA frames (HuskyLens RTSP).
struct PixelBufferPreviewView: NSViewRepresentable {
    @ObservedObject var store: PixelBufferStore

    func makeNSView(context: Context) -> PixelHostView {
        let view = PixelHostView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        view.layer?.contentsGravity = .resizeAspectFill
        return view
    }

    func updateNSView(_ nsView: PixelHostView, context: Context) {
        nsView.mirrored = store.mirrored
        if let image = store.cgImage {
            nsView.display(image)
        }
    }
}

@MainActor
public final class PixelBufferStore: ObservableObject {
    @Published public private(set) var revision: UInt64 = 0
    public private(set) var cgImage: CGImage?
    public var mirrored = true

    public func update(pixelBuffer: CVPixelBuffer) {
        update(image: Self.cgImage(from: pixelBuffer))
    }

    public func update(image: CGImage?) {
        cgImage = image
        revision &+= 1
    }

    /// Converts off the main actor. The buffer is freshly allocated per frame by the ffmpeg
    /// reader and never mutated after delivery, so reading it here is safe.
    nonisolated public static func makeImage(from pixelBuffer: CVPixelBuffer) -> CGImage? {
        cgImage(from: pixelBuffer)
    }

    nonisolated private static func cgImage(from pb: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let w = CVPixelBufferGetWidth(pb)
        let h = CVPixelBufferGetHeight(pb)
        let row = CVPixelBufferGetBytesPerRow(pb)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.union(
            CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
        )
        guard let ctx = CGContext(
            data: base,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: row,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else { return nil }
        return ctx.makeImage()
    }
}

final class PixelHostView: NSView {
    var mirrored = true
    private let imageLayer = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(imageLayer)
        imageLayer.contentsGravity = .resizeAspectFill
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func display(_ image: CGImage) {
        imageLayer.contents = image
        applyMirror()
    }

    override func layout() {
        super.layout()
        imageLayer.frame = bounds
        applyMirror()
    }

    private func applyMirror() {
        // Mirror around the layer center so aspect-fill content stays centered.
        var t = CGAffineTransform.identity
        if mirrored {
            t = t.translatedBy(x: bounds.width, y: 0).scaledBy(x: -1, y: 1)
        }
        imageLayer.setAffineTransform(t)
    }
}
