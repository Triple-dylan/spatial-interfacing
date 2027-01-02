import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Foundation
import ImageIO

/// Everything needed to draw one X-ray picture.
public struct XRayRenderInput: @unchecked Sendable {
    public var camera: CVPixelBuffer?
    /// Camera picture size (after orientation).
    public var videoSize: Vec2
    public var personMask: CGImage?
    public var bones: [BonePlacement]
    /// Window in view points (top-left origin).
    public var box: CGRectLike
    public var viewSize: Vec2
    public var mirrored: Bool
    /// Output pixels per view point.
    public var scale: Double
    /// Seconds, for the film grain.
    public var time: Double

    public init(camera: CVPixelBuffer?, videoSize: Vec2, personMask: CGImage?, bones: [BonePlacement],
                box: CGRectLike, viewSize: Vec2, mirrored: Bool, scale: Double, time: Double) {
        self.camera = camera
        self.videoSize = videoSize
        self.personMask = personMask
        self.bones = bones
        self.box = box
        self.viewSize = viewSize
        self.mirrored = mirrored
        self.scale = scale
        self.time = time
    }
}

/// Draws the inside of the X-ray window: the camera picture turned into dark film,
/// a faint glow where your body is, and the bone pictures placed on your joints.
public final class XRayCompositor: @unchecked Sendable {
    public struct Look: Sendable {
        public var background = (r: 0.004, g: 0.012, b: 0.024)
        public var tissueTint = (r: 0.35, g: 0.62, b: 0.85)
        public var boneTint = (r: 0.86, g: 0.96, b: 1.0)
        public var bloomTint = (r: 0.35 * 0.45, g: 0.75 * 0.45, b: 1.0 * 0.45)
        public var soft = 0.22, core = 0.18, rim = 0.35, camera = 0.04
        public var vignetteEdge = 0.62
        public var grain = 0.012
    }

    public let atlas: XRayAtlas
    public var look = Look()
    private let directory: URL
    private let context: CIContext
    private var images: [String: CIImage] = [:]
    private let lock = NSLock()

    public init(directory: URL, atlas: XRayAtlas, context: CIContext = XRayCompositor.makeContext()) {
        self.directory = directory
        self.atlas = atlas
        self.context = context
    }

    /// Works on the stored (gamma) values directly, so glows and screen blends look
    /// the same as the reference renders instead of washing out in linear light.
    public static func makeContext() -> CIContext {
        CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    }

    /// The app's bundled bone pictures, or nil if they are missing.
    public static func bundled() -> XRayCompositor? {
        guard let dir = XRayAtlas.bundledDirectory(), let atlas = try? XRayAtlas.load(from: dir) else { return nil }
        return XRayCompositor(directory: dir, atlas: atlas)
    }

    func sprite(_ key: String) -> CIImage? {
        lock.lock()
        defer { lock.unlock() }
        if let img = images[key] { return img }
        guard let s = atlas.sprites[key],
              let src = CGImageSourceCreateWithURL(directory.appendingPathComponent(s.file) as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let img = CIImage(cgImage: cg)
        images[key] = img
        return img
    }

    /// View points → output pixels (bottom-left origin, as Core Image expects).
    static func viewToOutput(box: CGRectLike, scale s: Double) -> CGAffineTransform {
        CGAffineTransform(a: s, b: 0, c: 0, d: -s, tx: -s * box.x, ty: s * (box.h + box.y))
    }

    /// Camera (or mask) image pixels → output pixels, with the same aspect-fill crop
    /// and mirroring as the on-screen preview.
    static func pictureToOutput(imageSize: CGSize, videoSize: Vec2, viewSize: Vec2, box: CGRectLike,
                                scale s: Double, mirrored: Bool) -> CGAffineTransform {
        let content = PreviewMapping.aspectFillContentRect(videoSize: videoSize, viewSize: viewSize)
        let w = max(1, Double(imageSize.width)), h = max(1, Double(imageSize.height))
        return CGAffineTransform(
            a: (mirrored ? -1 : 1) * s * content.w / w, b: 0, c: 0, d: s * content.h / h,
            tx: s * (content.x - box.x + (mirrored ? content.w : 0)),
            ty: s * (box.h - content.y + box.y - content.h)
        )
    }

    /// Sprite pixels (top-left origin) → output pixels.
    static func spriteToOutput(spriteHeight: Double, placement: Affine2, box: CGRectLike, scale: Double) -> CGAffineTransform {
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: spriteHeight)
        let t = CGAffineTransform(a: placement.a, b: placement.b, c: placement.c, d: placement.d, tx: placement.tx, ty: placement.ty)
        return flip.concatenating(t).concatenating(viewToOutput(box: box, scale: scale))
    }

    private func matrix(_ img: CIImage, r: Double, g: Double, b: Double, bias: (Double, Double, Double) = (0, 0, 0)) -> CIImage {
        let f = CIFilter.colorMatrix()
        f.inputImage = img
        f.rVector = CIVector(x: r, y: 0, z: 0, w: 0)
        f.gVector = CIVector(x: 0, y: g, z: 0, w: 0)
        f.bVector = CIVector(x: 0, y: 0, z: b, w: 0)
        f.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        f.biasVector = CIVector(x: bias.0, y: bias.1, z: bias.2, w: 0)
        return f.outputImage ?? img
    }

    private func screen(_ top: CIImage, over bottom: CIImage) -> CIImage {
        let f = CIFilter.screenBlendMode()
        f.inputImage = top
        f.backgroundImage = bottom
        return f.outputImage ?? bottom
    }

    private func add(_ a: CIImage, _ b: CIImage) -> CIImage {
        let f = CIFilter.additionCompositing()
        f.inputImage = a
        f.backgroundImage = b
        return f.outputImage ?? b
    }

    private func blur(_ img: CIImage, _ sigma: Double, _ extent: CGRect) -> CIImage {
        img.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: extent)
    }

    /// Just the bones, white on black (used by the picture and by tests).
    public func boneLayer(_ input: XRayRenderInput, extent: CGRect) -> CIImage {
        var acc = CIImage(color: .black).cropped(to: extent)
        for p in input.bones where p.opacity > 0.01 {
            guard let img = sprite(p.sprite) else { continue }
            let t = Self.spriteToOutput(spriteHeight: Double(img.extent.height), placement: p.transform, box: input.box, scale: input.scale)
            var placed = img.samplingLinear().transformed(by: t)
            if p.opacity < 0.999 {
                let o = min(1, max(0, p.opacity))
                placed = matrix(placed, r: o, g: o, b: o)
            }
            acc = screen(placed, over: acc).cropped(to: extent)
        }
        return acc
    }

    public func render(_ input: XRayRenderInput) -> CGImage? {
        let W = max(1, (input.box.w * input.scale).rounded())
        let H = max(1, (input.box.h * input.scale).rounded())
        let extent = CGRect(x: 0, y: 0, width: W, height: H)
        let black = CIImage(color: .black).cropped(to: extent)
        let L = look

        // Body glow from the person outline: soft fill, a thicker middle and a bright rim.
        var tissue = black
        if let maskCG = input.personMask {
            let m = CIImage(cgImage: maskCG)
            let t = Self.pictureToOutput(imageSize: m.extent.size, videoSize: input.videoSize, viewSize: input.viewSize,
                                         box: input.box, scale: input.scale, mirrored: input.mirrored)
            let mask = m.samplingLinear().transformed(by: t).composited(over: black).cropped(to: extent)
            let soft = blur(mask, max(2, W / 90), extent)
            let wide = blur(mask, max(6, W / 30), extent)
            let core = blur(mask, max(8, W / 14), extent)
            let diff = CIFilter.subtractBlendMode()
            diff.inputImage = wide
            diff.backgroundImage = soft
            let rim = (diff.outputImage ?? black).applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
            ])
            tissue = add(matrix(soft, r: L.soft, g: L.soft, b: L.soft), matrix(core, r: L.core, g: L.core, b: L.core))
            tissue = add(tissue, matrix(rim, r: L.rim, g: L.rim, b: L.rim))
        }
        // A whisper of the real camera picture so it still reads as you.
        if let cam = input.camera {
            let c = CIImage(cvPixelBuffer: cam)
            let t = Self.pictureToOutput(imageSize: c.extent.size, videoSize: input.videoSize, viewSize: input.viewSize,
                                         box: input.box, scale: input.scale, mirrored: input.mirrored)
            let gray = c.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.0])
                .transformed(by: t).composited(over: black).cropped(to: extent)
            tissue = add(tissue, matrix(gray, r: L.camera, g: L.camera, b: L.camera))
        }
        let film = matrix(tissue, r: L.tissueTint.r, g: L.tissueTint.g, b: L.tissueTint.b,
                          bias: (L.background.r, L.background.g, L.background.b)).cropped(to: extent)

        let bones = boneLayer(input, extent: extent)
        let bonesLit = matrix(bones, r: L.boneTint.r, g: L.boneTint.g, b: L.boneTint.b)
        let bloom = matrix(blur(bones, max(3, W / 70), extent), r: L.bloomTint.r, g: L.bloomTint.g, b: L.bloomTint.b)
        var out = screen(bloom, over: screen(bonesLit, over: film)).cropped(to: extent)

        // Darker toward the corners, like film on a light box.
        let halfDiag = hypot(W, H) / 2
        let vig = CIFilter.radialGradient()
        vig.center = CGPoint(x: W / 2, y: H / 2)
        vig.radius0 = Float(halfDiag * 0.35)
        vig.radius1 = Float(halfDiag)
        vig.color0 = CIColor(red: 1, green: 1, blue: 1)
        vig.color1 = CIColor(red: L.vignetteEdge, green: L.vignetteEdge, blue: L.vignetteEdge)
        if let v = vig.outputImage?.cropped(to: extent) {
            let mul = CIFilter.multiplyCompositing()
            mul.inputImage = v
            mul.backgroundImage = out
            out = mul.outputImage ?? out
        }
        // Fine film grain that moves every frame.
        if L.grain > 0, let noise = CIFilter.randomGenerator().outputImage {
            let shift = CGAffineTransform(translationX: CGFloat((input.time * 7919).truncatingRemainder(dividingBy: 997)),
                                          y: CGFloat((input.time * 104_729).truncatingRemainder(dividingBy: 991)))
            let f = CIFilter.colorMatrix()
            f.inputImage = noise.transformed(by: shift).cropped(to: extent)
            let g = 2 * L.grain
            f.rVector = CIVector(x: g, y: 0, z: 0, w: 0)
            f.gVector = CIVector(x: g, y: 0, z: 0, w: 0)
            f.bVector = CIVector(x: g, y: 0, z: 0, w: 0)
            f.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            f.biasVector = CIVector(x: -L.grain, y: -L.grain, z: -L.grain, w: 0)
            if let n = f.outputImage { out = add(n, out) }
        }
        return context.createCGImage(out.cropped(to: extent), from: extent, format: .RGBA8,
                                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}
