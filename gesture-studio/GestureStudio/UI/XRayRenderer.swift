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

/// Turns the part of the camera image under an X-ray window into a sci-fi
/// scanner view: the picture dimmed to a faint cyan hologram, every outline
/// (skin, hands, face, objects) lit up as glowing cyan edges with bloom, and
/// fine scan lines. Grid, sweep line and flicker are drawn by the overlay.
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
        let output = Self.scanner(image, bounds: bounds)
        return context.createCGImage(output, from: bounds)
    }

    /// Render the scanner look for any image (used by the app and by tests).
    public func render(image: CIImage) -> CGImage? {
        let bounds = image.extent
        return context.createCGImage(Self.scanner(image, bounds: bounds), from: bounds)
    }

    /// The scanner filter chain. `image` must already sit at the origin of `bounds`.
    nonisolated public static func scanner(_ image: CIImage, bounds: CGRect) -> CIImage {
        // Soften camera noise first so only real outlines light up.
        let sigma = max(1.5, Double(bounds.width) / 450)
        let gray = CIFilter.colorControls()
        gray.inputImage = image.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: bounds)
        gray.saturation = 0
        gray.contrast = 1.05
        guard let grayImage = gray.outputImage else { return image }

        // Outline strength (gradient magnitude).
        let edges = CIFilter.edges()
        edges.inputImage = grayImage
        edges.intensity = 3.2
        guard let rawEdges = edges.outputImage else { return image }
        // Drop faint texture, keep real outlines crisp.
        let curve = CIFilter.toneCurve()
        curve.inputImage = rawEdges
        curve.point0 = CGPoint(x: 0, y: 0)
        curve.point1 = CGPoint(x: 0.1, y: 0)
        curve.point2 = CGPoint(x: 0.28, y: 0.35)
        curve.point3 = CGPoint(x: 0.5, y: 0.85)
        curve.point4 = CGPoint(x: 1, y: 1)
        guard let strong = curve.outputImage else { return image }
        // Edges → cyan (using brightness of the edge image as the strength).
        let cyan = CIFilter.colorMatrix()
        cyan.inputImage = strong
        cyan.rVector = CIVector(x: 0.08, y: 0.08, z: 0.08, w: 0)
        cyan.gVector = CIVector(x: 0.3, y: 0.3, z: 0.3, w: 0)
        cyan.bVector = CIVector(x: 0.32, y: 0.32, z: 0.32, w: 0)
        cyan.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        cyan.biasVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        guard let glowing = cyan.outputImage?.cropped(to: bounds) else { return image }
        let bloom = glowing.clampedToExtent().applyingGaussianBlur(sigma: max(4, sigma * 2.5)).cropped(to: bounds)

        // Base: the picture as a faint, dark cyan hologram.
        let dim = CIFilter.colorMatrix()
        dim.inputImage = grayImage
        dim.rVector = CIVector(x: 0.09, y: 0, z: 0, w: 0)
        dim.gVector = CIVector(x: 0, y: 0.3, z: 0, w: 0)
        dim.bVector = CIVector(x: 0, y: 0, z: 0.38, w: 0)
        dim.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        dim.biasVector = CIVector(x: 0, y: 0.005, z: 0.012, w: 1)
        guard let base = dim.outputImage else { return image }

        var out = add(glowing, onto: base)
        out = add(bloom.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0.75, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0.75, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0.75, w: 0),
        ]), onto: out)

        // Fine horizontal scan lines.
        let stripes = CIFilter.stripesGenerator()
        stripes.color0 = CIColor(red: 0, green: 0, blue: 0, alpha: 0.14)
        stripes.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 0)
        stripes.width = 1.5
        stripes.sharpness = 1
        if let lines = stripes.outputImage?
            .transformed(by: CGAffineTransform(rotationAngle: .pi / 2))
            .cropped(to: bounds) {
            out = lines.composited(over: out)
        }

        // Darker toward the edges.
        let vignette = CIFilter.vignette()
        vignette.inputImage = out
        vignette.intensity = 0.8
        vignette.radius = 1.5
        return (vignette.outputImage ?? out).cropped(to: bounds)
    }

    nonisolated private static func add(_ top: CIImage, onto bottom: CIImage) -> CIImage {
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
