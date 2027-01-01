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
/// radiograph: grayscale, inverted, pushed toward black, cold blue-white tint,
/// film grain and a vignette. The glowing bones are drawn on top by the overlay.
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
        mirrored: Bool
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

        var image = source.cropped(to: cropRect)
            .transformed(by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY))
        if mirrored {
            image = image.transformed(by: CGAffineTransform(scaleX: -1, y: 1)
                .translatedBy(x: -cropRect.width, y: 0))
        }
        let bounds = CGRect(origin: .zero, size: cropRect.size)

        let gray = CIFilter.colorControls()
        gray.inputImage = image
        gray.saturation = 0
        gray.contrast = 1.1
        guard let grayImage = gray.outputImage else { return nil }

        // Radiograph: light areas (walls, skin) go dark, dark areas glow faintly.
        let invert = CIFilter.colorInvert()
        invert.inputImage = grayImage
        guard let inverted = invert.outputImage else { return nil }

        // Push most of the picture toward black so the bones drawn on top stand out.
        let curve = CIFilter.toneCurve()
        curve.inputImage = inverted
        curve.point0 = CGPoint(x: 0.0, y: 0.0)
        curve.point1 = CGPoint(x: 0.35, y: 0.02)
        curve.point2 = CGPoint(x: 0.6, y: 0.14)
        curve.point3 = CGPoint(x: 0.85, y: 0.42)
        curve.point4 = CGPoint(x: 1.0, y: 0.7)
        guard let curved = curve.outputImage else { return nil }

        // Cold blue-white film tint.
        let tint = CIFilter.colorMatrix()
        tint.inputImage = curved
        tint.rVector = CIVector(x: 0.78, y: 0, z: 0, w: 0)
        tint.gVector = CIVector(x: 0, y: 0.9, z: 0, w: 0)
        tint.bVector = CIVector(x: 0, y: 0, z: 1.05, w: 0)
        tint.biasVector = CIVector(x: 0.0, y: 0.008, z: 0.025, w: 0)
        guard let tinted = tint.outputImage else { return nil }

        // Fine film grain.
        var grained = tinted
        if let noise = CIFilter.randomGenerator().outputImage {
            let faint = CIFilter.colorMatrix()
            faint.inputImage = noise.cropped(to: bounds)
            faint.rVector = CIVector(x: 0.05, y: 0, z: 0, w: 0)
            faint.gVector = CIVector(x: 0.05, y: 0, z: 0, w: 0)
            faint.bVector = CIVector(x: 0.06, y: 0, z: 0, w: 0)
            faint.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            faint.biasVector = CIVector(x: -0.02, y: -0.02, z: -0.02, w: 1)
            let add = CIFilter.additionCompositing()
            add.inputImage = faint.outputImage
            add.backgroundImage = tinted
            grained = add.outputImage ?? tinted
        }

        // Darker toward the edges, like a lit film on a light box.
        let vignette = CIFilter.vignette()
        vignette.inputImage = grained
        vignette.intensity = 0.9
        vignette.radius = 1.4
        let output = (vignette.outputImage ?? grained).cropped(to: bounds)

        return context.createCGImage(output, from: bounds)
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
