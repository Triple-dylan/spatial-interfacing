import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Foundation
import Metal
import os

/// Newest camera frame, written from any capture thread and read on the main thread.
public final class LatestPixelBuffer: @unchecked Sendable {
    private var lock = os_unfair_lock()
    private var buffer: CVPixelBuffer?
    private var counter: UInt64 = 0

    public init() {}

    public func store(_ pixelBuffer: CVPixelBuffer) {
        os_unfair_lock_lock(&lock)
        buffer = pixelBuffer
        counter &+= 1
        os_unfair_lock_unlock(&lock)
    }

    /// The frame and a counter that changes whenever a new frame arrives.
    public func latest() -> (CVPixelBuffer, UInt64)? {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard let buffer else { return nil }
        return (buffer, counter)
    }

    public func clear() {
        os_unfair_lock_lock(&lock)
        buffer = nil
        os_unfair_lock_unlock(&lock)
    }
}

/// Turns the part of the camera image under an X-ray window into a dark
/// radiograph background: near-black film, the person's body as a faint
/// see-through glow (from Vision's person mask), and only a trace of the real
/// picture. The glowing bones are drawn on top by the overlay.
@MainActor
public final class XRayRenderer {
    private let context: CIContext

    public init() {
        if let device = MTLCreateSystemDefaultDevice() {
            context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        } else {
            context = CIContext(options: [.cacheIntermediates: false])
        }
    }

    /// Render the X-ray image for `windowRect` (view points). Nil if the window is off the video.
    public func render(
        pixelBuffer: CVPixelBuffer,
        windowRect: CGRectLike,
        viewSize: Vec2,
        mirrored: Bool,
        personMask: CVPixelBuffer? = nil
    ) -> CGImage? {
        let source = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = source.extent
        guard extent.width > 1, extent.height > 1, windowRect.w > 4, windowRect.h > 4 else { return nil }
        let videoSize = Vec2(Double(extent.width), Double(extent.height))
        guard let crop = Self.clampedCrop(
            windowRect: windowRect, videoSize: videoSize, viewSize: viewSize, mirrored: mirrored
        ) else { return nil }

        // Capture space is top-left origin; Core Image is bottom-left.
        let cropRect = CGRect(
            x: crop.x * videoSize.x,
            y: (1 - crop.y - crop.h) * videoSize.y,
            width: crop.w * videoSize.x,
            height: crop.h * videoSize.y
        ).integral.intersection(extent)
        guard cropRect.width >= 2, cropRect.height >= 2 else { return nil }
        let bounds = CGRect(origin: .zero, size: cropRect.size)

        func place(_ image: CIImage) -> CIImage {
            var out = image.cropped(to: cropRect)
                .transformed(by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY))
            if mirrored {
                out = out.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -cropRect.width, y: 0))
            }
            return out
        }

        // Film base: almost black with a cold tint.
        var film = CIImage(color: CIColor(red: 0.01, green: 0.025, blue: 0.05)).cropped(to: bounds)

        // Soft tissue: the person's outline as a faint blue-grey glow.
        if let personMask {
            var mask = CIImage(cvPixelBuffer: personMask)
            let sx = extent.width / max(1, mask.extent.width)
            let sy = extent.height / max(1, mask.extent.height)
            mask = mask.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            let soft = mask.clampedToExtent().applyingGaussianBlur(sigma: 6).cropped(to: extent)
            let tissue = CIFilter.colorMatrix()
            tissue.inputImage = place(soft)
            tissue.rVector = CIVector(x: 0.126, y: 0, z: 0, w: 0)
            tissue.gVector = CIVector(x: 0.193, y: 0, z: 0, w: 0)
            tissue.bVector = CIVector(x: 0.244, y: 0, z: 0, w: 0)
            tissue.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            tissue.biasVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            if let t = tissue.outputImage {
                film = add(t, onto: film)
            }
        }

        // A trace of the real picture so the scene still reads, softened.
        let gray = CIFilter.colorControls()
        gray.inputImage = place(source).clampedToExtent().applyingGaussianBlur(sigma: 1.5).cropped(to: bounds)
        gray.saturation = 0
        let trace = CIFilter.colorMatrix()
        trace.inputImage = gray.outputImage
        let k: CGFloat = personMask == nil ? 0.16 : 0.07
        trace.rVector = CIVector(x: 0.8 * k, y: 0, z: 0, w: 0)
        trace.gVector = CIVector(x: 0, y: 0.9 * k, z: 0, w: 0)
        trace.bVector = CIVector(x: 0, y: 0, z: 1.0 * k, w: 0)
        trace.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        trace.biasVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        if let t = trace.outputImage {
            film = add(t, onto: film)
        }

        // Darker toward the edges, like film on a light box.
        let vignette = CIFilter.vignette()
        vignette.inputImage = film
        vignette.intensity = 0.7
        vignette.radius = 1.6
        let output = (vignette.outputImage ?? film).cropped(to: bounds)
        return context.createCGImage(output, from: bounds)
    }

    private func add(_ top: CIImage, onto bottom: CIImage) -> CIImage {
        let add = CIFilter.additionCompositing()
        add.inputImage = top
        add.backgroundImage = bottom
        return add.outputImage ?? bottom
    }

    /// Part of the video (normalized, top-left origin) under `windowRect`, clamped to the frame.
    nonisolated public static func clampedCrop(
        windowRect: CGRectLike,
        videoSize: Vec2,
        viewSize: Vec2,
        mirrored: Bool
    ) -> CGRectLike? {
        let content = PreviewMapping.aspectFillContentRect(videoSize: videoSize, viewSize: viewSize)
        guard content.w > 0, content.h > 0 else { return nil }
        var x0 = (windowRect.minX - content.x) / content.w
        var x1 = (windowRect.maxX - content.x) / content.w
        let y0 = Geometry.clamp((windowRect.minY - content.y) / content.h, 0, 1)
        let y1 = Geometry.clamp((windowRect.maxY - content.y) / content.h, 0, 1)
        if mirrored {
            (x0, x1) = (1 - x1, 1 - x0)
        }
        x0 = Geometry.clamp(x0, 0, 1)
        x1 = Geometry.clamp(x1, 0, 1)
        guard x1 - x0 > 0.001, y1 - y0 > 0.001 else { return nil }
        return CGRectLike(x: x0, y: y0, w: x1 - x0, h: y1 - y0)
    }
}
