import AppKit
import SwiftUI
import XCTest
@testable import GestureStudio

final class XRayAnatomyTests: XCTestCase {
    func testAffineMapsThreePointsExactly() throws {
        let m = try XCTUnwrap(Affine2.mapping(
            from: (Vec2(-0.5, 0), Vec2(0.5, 0), Vec2(0, 1.12)),
            to: (Vec2(100, 200), Vec2(190, 210), Vec2(140, 310))
        ))
        assertNear(m.apply(Vec2(-0.5, 0)), Vec2(100, 200))
        assertNear(m.apply(Vec2(0.5, 0)), Vec2(190, 210))
        assertNear(m.apply(Vec2(0, 1.12)), Vec2(140, 310))
    }

    func testSkullSitsOnTheFace() throws {
        let face = FaceAnatomy(leftEye: Vec2(500, 300), rightEye: Vec2(400, 300), mouth: Vec2(450, 400))
        XCTAssertEqual(face.leftEye.x, 400, "screen-left eye comes first")
        let m = try XCTUnwrap(BoneShapes.skullFrame(face))
        let top = m.apply(Vec2(0, -1.62))
        let chin = m.apply(Vec2(0, 1.87))
        XCTAssertLessThan(top.y, 300, "skull top above the eyes")
        XCTAssertGreaterThan(chin.y, 400, "chin below the mouth")
    }

    func testSplinePassesThroughItsPoints() {
        let pts = [Vec2(0, 0), Vec2(10, 0), Vec2(10, 10), Vec2(0, 10)]
        let segs = Spline.catmullRom(pts, closed: true)
        XCTAssertEqual(segs.count, 4)
        XCTAssertEqual(segs[1].start, Vec2(10, 0))
        XCTAssertEqual(segs[3].end, Vec2(0, 0))
    }

    func testLongBoneIsWiderAtTheEnds() {
        let pts = BoneShapes.longBone(from: Vec2(0, 0), to: Vec2(100, 0), width: 10)
        let endWidth = pts.filter { $0.x < 8 }.map { abs($0.y) }.max() ?? 0
        let midWidth = pts.filter { abs($0.x - 50) < 1 }.map { abs($0.y) }.max() ?? 0
        XCTAssertGreaterThan(endWidth, midWidth)
    }

    func testSmootherSteadiesJitter() {
        let s = AnatomySmoother()
        var last = Vec2(0, 0)
        var maxJump = 0.0
        for i in 0..<60 {
            let jitter = (i % 2 == 0) ? 6.0 : -6.0
            let p = s.smooth("k", Vec2(300 + jitter, 200), t: Double(i) / 30)
            if i > 10 { maxJump = max(maxJump, Geometry.dist(p, last)) }
            last = p
        }
        XCTAssertLessThan(maxJump, 6, "12 px frame-to-frame jitter is calmed down")
    }

    func testEveryPartAddsBones() {
        let frame = XRaySnapshot.sampleFrame
        XCTAssertGreaterThan(XRayBoneRenderer.ink(for: AnatomyFrame(faces: frame.faces), hands: []).items.count, 30, "skull and teeth")
        let body = XRayBoneRenderer.ink(for: AnatomyFrame(bodies: frame.bodies), hands: []).items.count
        XCTAssertGreaterThan(body, 60, "ribs, spine, arms, pelvis, legs, feet")
        XCTAssertGreaterThan(XRayBoneRenderer.ink(for: .empty, hands: [XRaySnapshot.sampleHand]).items.count, 20, "hand")
    }

    func testFadesInWhenFoundAndOutWhenLost() {
        let s = AnatomySmoother()
        let face = FaceAnatomy(leftEye: Vec2(400, 300), rightEye: Vec2(500, 300), mouth: Vec2(450, 410))
        _ = s.smooth(AnatomyFrame(faces: [face]), t: 10)
        XCTAssertLessThan(s.current(t: 10.05).faces.first?.opacity ?? 1, 0.5, "fades in")
        _ = s.smooth(AnatomyFrame(faces: [face]), t: 10.3)
        XCTAssertEqual(s.current(t: 10.3).faces.first?.opacity ?? 0, 1, accuracy: 0.01)
        _ = s.smooth(AnatomyFrame(), t: 10.35)
        let fading = s.current(t: 10.5).faces.first?.opacity ?? 0
        XCTAssertGreaterThan(fading, 0.1, "still visible just after it's lost")
        XCTAssertLessThan(fading, 1)
        XCTAssertTrue(s.current(t: 11).faces.isEmpty, "gone after the fade")
    }

    /// Renders only the skeleton (transparent background) with the app's own drawing
    /// code, at joints measured on a real camera frame, and prints it to the log so
    /// it can be laid over that frame and checked by eye.
    @MainActor
    func testRenderSkeletonForRealFrame() throws {
        try renderAndPrint(name: "skeleton-real", size: CGSize(width: 1300, height: 1300),
                           frame: XRaySnapshot.realFrame, hands: [])
        try renderAndPrint(name: "hands", size: CGSize(width: 900, height: 700),
                           frame: .empty, hands: [XRaySnapshot.hand(wrist: Vec2(300, 620), scale: 1, thumbLeft: false),
                                                   XRaySnapshot.hand(wrist: Vec2(620, 640), scale: 1, thumbLeft: true)])
    }

    @MainActor
    private func renderAndPrint(name: String, size: CGSize, frame: AnatomyFrame, hands: [[Vec2]]) throws {
        let view = Canvas { context, _ in
            XRayBoneRenderer.render(XRayBoneRenderer.ink(for: frame, hands: hands), in: context)
        }.frame(width: size.width, height: size.height)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        renderer.isOpaque = false
        let cg = try XCTUnwrap(renderer.cgImage, "renders \(name)")
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
        let dir = URL(fileURLWithPath: "/tmp/gesture-studio-snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try png.write(to: dir.appendingPathComponent("\(name).png"))
        let b64 = png.base64EncodedString()
        print("SNAPSHOT-BEGIN \(name)")
        var i = b64.startIndex
        while i < b64.endIndex {
            let j = b64.index(i, offsetBy: 120, limitedBy: b64.endIndex) ?? b64.endIndex
            print("SNAP[\(name)]:" + b64[i..<j])
            i = j
        }
        print("SNAPSHOT-END \(name)")
    }

    private func downscaled(_ image: CGImage, by f: Int) -> CGImage? {
        let w = image.width / f, h = image.height / f
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    private func assertNear(_ a: Vec2, _ b: Vec2, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: 1e-6, file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: 1e-6, file: file, line: line)
    }
}

enum XRaySnapshot {
    static let sampleFrame = AnatomyFrame(
        faces: [FaceAnatomy(leftEye: Vec2(405, 300), rightEye: Vec2(495, 300), mouth: Vec2(450, 402))],
        bodies: [BodyAnatomy(joints: [
            .nose: Vec2(450, 350), .neck: Vec2(450, 560),
            .leftShoulder: Vec2(285, 575), .rightShoulder: Vec2(615, 575),
            .leftElbow: Vec2(235, 800), .rightElbow: Vec2(690, 780),
            .leftWrist: Vec2(215, 1000), .rightWrist: Vec2(770, 930),
            .root: Vec2(450, 1040), .leftHip: Vec2(385, 1045), .rightHip: Vec2(515, 1045),
            .leftKnee: Vec2(375, 1260), .rightKnee: Vec2(525, 1260),
            .leftAnkle: Vec2(370, 1450), .rightAnkle: Vec2(530, 1450),
        ])]
    )

    /// Joints measured on a real camera frame (eyes, mouth, shoulders), in a
    /// 1300 x 1300 crop that starts at (500, 250) of that frame.
    static let realFrame = AnatomyFrame(
        faces: [FaceAnatomy(leftEye: Vec2(525, 409), rightEye: Vec2(740, 409), mouth: Vec2(627, 583))],
        bodies: [BodyAnatomy(joints: [
            .neck: Vec2(629, 964), .leftShoulder: Vec2(110, 983), .rightShoulder: Vec2(1174, 983),
        ])]
    )

    static var sampleHand: [Vec2] { hand(wrist: Vec2(770, 930), scale: 0.55, thumbLeft: true) }

    /// An open hand, fingers up. `thumbLeft` puts the thumb on the screen-left side.
    static func hand(wrist: Vec2, scale: Double, thumbLeft: Bool) -> [Vec2] {
        let side: Double = thumbLeft ? 1 : -1
        func pt(_ angle: Double, _ r: Double) -> Vec2 {
            let a = angle * side * .pi / 180
            return Vec2(wrist.x + r * sin(a) * scale, wrist.y - r * cos(a) * scale)
        }
        var j = [wrist, pt(-38, 70), pt(-45, 130), pt(-50, 180), pt(-53, 220)]
        for (angle, radii) in [(-14.0, [170.0, 240, 285, 320]), (-2, [175, 255, 305, 345]), (9, [170, 245, 292, 328]), (20, [160, 220, 258, 286])] {
            j += radii.map { pt(angle, $0) }
        }
        return j
    }
}
