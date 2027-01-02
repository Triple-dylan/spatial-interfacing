import CoreImage
import CoreVideo
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import GestureStudio

/// Draws the X-ray window the way the app does, for face and shoulder points from a
/// real frame, and checks the bones land where they should. The pictures are also
/// printed into the test log so they can be looked at.
final class XRayRenderTests: XCTestCase {
    let viewSize = Vec2(1285, 800)
    let box = CGRectLike(x: 380, y: 60, w: 500, h: 720)

    private func compositor() throws -> XRayCompositor {
        try XCTUnwrap(XRayCompositor.bundled(), "bone pictures bundled")
    }

    private func bones(_ c: XRayCompositor) -> [BonePlacement] {
        SkeletonRig.place(BodyLandmarks(points: XRayRigTests.realFrame), atlas: c.atlas, viewSize: viewSize, previewMirrored: true)
    }

    /// A plain grey camera frame and an oval "person" outline.
    private func fakeScene() throws -> (CVPixelBuffer, CGImage) {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 1285, 800, kCVPixelFormatType_32BGRA, nil, &pb)
        let buffer = try XCTUnwrap(pb)
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<800 {
            for x in 0..<1285 {
                let v = UInt8(90 + (x * 60) / 1285)
                base[y * row + x * 4] = v; base[y * row + x * 4 + 1] = v; base[y * row + x * 4 + 2] = v; base[y * row + x * 4 + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let ctx = CGContext(data: nil, width: 320, height: 200, bitsPerComponent: 8, bytesPerRow: 320,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: 0, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: 118, y: 92, width: 50, height: 66))      // head
        ctx.fillEllipse(in: CGRect(x: 80, y: -60, width: 130, height: 130))   // shoulders and chest
        return (buffer, ctx.makeImage()!)
    }

    private func luma(_ img: CGImage, at p: Vec2, scale: Double) -> Double {
        let x = Int((p.x - box.x) * scale), y = Int((p.y - box.y) * scale)
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y), width: img.width, height: img.height))
        let d = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return (Double(d[0]) + Double(d[1]) + Double(d[2])) / (3 * 255)
    }

    func testBonesLandOnTheBodyAndTheRestStaysDark() throws {
        let c = try compositor()
        let (camera, mask) = try fakeScene()
        let scale = 2.0
        let input = XRayRenderInput(camera: camera, videoSize: viewSize, personMask: mask, bones: bones(c),
                                    box: box, viewSize: viewSize, mirrored: false, scale: scale, time: 1)
        let img = try XCTUnwrap(c.render(input))
        XCTAssertEqual(img.width, 1000)
        XCTAssertEqual(img.height, 1440)

        let pts = XRayRigTests.realFrame
        let forehead = Vec2((pts["eye_L"]!.x + pts["eye_R"]!.x) / 2, pts["eye_L"]!.y - 70)
        let spine = Vec2((pts["shoulder_L"]!.x + pts["shoulder_R"]!.x) / 2, 640)
        let empty = Vec2(box.x + 30, box.y + 40)
        let bone = max(luma(img, at: forehead, scale: scale), luma(img, at: spine, scale: scale))
        let dark = luma(img, at: empty, scale: scale)
        print("xray render: bone \(bone) empty \(dark)")
        XCTAssertGreaterThan(bone, 0.3, "bones are bright")
        XCTAssertLessThan(dark, 0.08, "empty film is dark")

        // Bones alone, white on black, for comparing with the reference render.
        let extent = CGRect(x: 0, y: 0, width: 1000, height: 1440)
        let layer = c.boneLayer(input, extent: extent)
        let bonesImg = try XCTUnwrap(XRayCompositor.makeContext().createCGImage(layer, from: extent, format: .L8,
                                                                                colorSpace: CGColorSpaceCreateDeviceGray()))
        Self.printImage("xray-bones", bonesImg, png: true)
        Self.printImage("xray-window", img, png: false)
    }

    static func printImage(_ name: String, _ img: CGImage, png: Bool) {
        let data = NSMutableData()
        let type = (png ? UTType.png : UTType.jpeg).identifier as CFString
        guard let dest = CGImageDestinationCreateWithData(data, type, 1, nil) else { return }
        CGImageDestinationAddImage(dest, img, png ? nil : [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return }
        let b64 = (data as Data).base64EncodedString()
        print("SNAPSHOT-BEGIN \(name)")
        var i = b64.startIndex
        while i < b64.endIndex {
            let j = b64.index(i, offsetBy: 8000, limitedBy: b64.endIndex) ?? b64.endIndex
            print("SNAP[\(name)]:" + b64[i..<j])
            i = j
        }
        print("SNAPSHOT-END \(name)")
    }
}
