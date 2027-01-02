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

    /// Sobel edge strength on a perceptual gray image, with faint texture cut off.
    nonisolated(unsafe) private static let edgeKernel: CIKernel? = CIKernel(source: """
    vec3 px(sampler p, vec2 d) { return sample(p, samplerTransform(p, d)).rgb; }
    kernel vec4 scannerEdges(sampler p, float gain, float lo, float span) {
        vec2 d = destCoord();
        vec3 a = px(p, d + vec2(-1.0, -1.0));
        vec3 b = px(p, d + vec2( 0.0, -1.0));
        vec3 c = px(p, d + vec2( 1.0, -1.0));
        vec3 l = px(p, d + vec2(-1.0,  0.0));
        vec3 r = px(p, d + vec2( 1.0,  0.0));
        vec3 f = px(p, d + vec2(-1.0,  1.0));
        vec3 g = px(p, d + vec2( 0.0,  1.0));
        vec3 h = px(p, d + vec2( 1.0,  1.0));
        vec3 gx = (c + 2.0 * r + h) - (a + 2.0 * l + f);
        vec3 gy = (f + 2.0 * g + h) - (a + 2.0 * b + c);
        vec3 m = sqrt(gx * gx + gy * gy);
        vec3 w = vec3(0.299, 0.587, 0.114);
        float lx = dot(gx, w);
        float ly = dot(gy, w);
        // Brightness outlines, or colour outlines (skin against a pale wall) if stronger.
        float e = max(sqrt(lx * lx + ly * ly), 0.75 * max(max(m.r, m.g), m.b)) * gain;
        e = pow(clamp((e - lo) / span, 0.0, 1.0), 1.1);
        return vec4(e, e, e, 1.0);
    }
    """)

    /// The scanner filter chain. `image` must already sit at the origin of `bounds`.
    /// Works in perceptual (gamma) values and converts back to linear at the end,
    /// so the numbers match how the look was tuned on real frames.
    nonisolated public static func scanner(_ image: CIImage, bounds: CGRect) -> CIImage {
        let w = Double(bounds.width)
        // Colour, in perceptual values, softened so camera noise doesn't light up.
        let pColor = image.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1.0 / 2.2])
            .clampedToExtent()
            .applyingGaussianBlur(sigma: max(1.5, w / 450))
            .cropped(to: bounds)
        let gray = CIFilter.colorControls()
        gray.inputImage = pColor
        gray.saturation = 0
        guard let p = gray.outputImage else { return image }

        // Glowing outlines.
        var edgeStrength: CIImage?
        if let kernel = edgeKernel {
            edgeStrength = kernel.apply(
                extent: bounds,
                roiCallback: { _, rect in rect.insetBy(dx: -1, dy: -1) },
                arguments: [pColor.clampedToExtent(), 2.2, 0.11, 0.45]
            )
        }
        if edgeStrength == nil {
            let edges = CIFilter.edges()
            edges.inputImage = p
            edges.intensity = 4
            edgeStrength = edges.outputImage
        }
        guard let e = edgeStrength?.cropped(to: bounds) else { return image }
        let glowing = e.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0.25 * 0.9, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0.95 * 0.9, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 1.0 * 0.9, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0),
        ])
        let bloom = glowing.clampedToExtent()
            .applyingGaussianBlur(sigma: max(4, w / 120))
            .cropped(to: bounds)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.78, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0.78, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0.78, w: 0),
            ])

        // The picture itself, as a faint dark-cyan hologram.
        let base = p.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1.3])
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.1, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0.34, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0.43, w: 0),
            ])

        var out = add(bloom, onto: add(glowing, onto: base))

        // Fine horizontal scan lines.
        let stripes = CIFilter.stripesGenerator()
        stripes.color0 = CIColor(red: 0, green: 0, blue: 0, alpha: 0.12)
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
        vignette.intensity = 0.5
        vignette.radius = 1.6
        let finished = (vignette.outputImage ?? out).cropped(to: bounds)
        // Back to linear light for display.
        return finished.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 2.2]).cropped(to: bounds)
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
