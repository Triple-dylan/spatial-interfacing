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
        XCTAssertGreaterThan(XRayBoneRenderer.ink(for: AnatomyFrame(faces: frame.faces), hands: []).items.count, 40, "skull and teeth")
        let body = XRayBoneRenderer.ink(for: AnatomyFrame(bodies: frame.bodies), hands: []).items.count
        XCTAssertGreaterThan(body, 60, "ribs, spine, arms, pelvis, legs, feet")
        XCTAssertGreaterThan(XRayBoneRenderer.ink(for: .empty, hands: [XRaySnapshot.sampleHand]).items.count, 20, "hand")
    }

    /// Renders the bones with the app's own drawing code and saves a picture,
    /// so the look can be checked by eye from the CI run.
    @MainActor
    func testRenderSnapshot() throws {
        let size = CGSize(width: 900, height: 1500)
        let renderer = ImageRenderer(content: XRaySnapshotView(size: size).frame(width: size.width, height: size.height))
        renderer.scale = 1
        let cg = try XCTUnwrap(renderer.cgImage, "snapshot renders")
        let rep = NSBitmapImageRep(cgImage: cg)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))

        // Bright bone pixels where the skull should be.
        var bright = 0
        for y in stride(from: 170, to: 470, by: 3) {
            for x in stride(from: 330, to: 570, by: 3) {
                if let c = rep.colorAt(x: x, y: y), c.brightnessComponent > 0.45 { bright += 1 }
            }
        }
        XCTAssertGreaterThan(bright, 150, "skull shows up bright on the dark film")

        let dir = URL(fileURLWithPath: "/tmp/gesture-studio-snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try png.write(to: dir.appendingPathComponent("xray-body.png"))
        // Also print it, so it can be pulled from the log if artifacts aren't reachable.
        let small = NSBitmapImageRep(cgImage: downscaled(cg, by: 2) ?? cg)
        if let jpeg = small.representation(using: .jpeg, properties: [.compressionFactor: 0.7]) {
            let b64 = jpeg.base64EncodedString()
            print("SNAPSHOT-BEGIN xray-body")
            var i = b64.startIndex
            while i < b64.endIndex {
                let j = b64.index(i, offsetBy: 120, limitedBy: b64.endIndex) ?? b64.endIndex
                print("SNAP:" + b64[i..<j])
                i = j
            }
            print("SNAPSHOT-END")
        }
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

    /// An open right hand at the right wrist, fingers up.
    static var sampleHand: [Vec2] {
        let wrist = Vec2(770, 930)
        func pt(_ angle: Double, _ r: Double) -> Vec2 {
            let a = angle * .pi / 180
            return Vec2(wrist.x + r * sin(a) * 0.55, wrist.y - r * cos(a) * 0.55)
        }
        var j = [wrist, pt(-38, 70), pt(-45, 130), pt(-50, 180), pt(-53, 220)]
        for (angle, radii) in [(-14.0, [170.0, 240, 285, 320]), (-2, [175, 255, 305, 345]), (9, [170, 245, 292, 328]), (20, [160, 220, 258, 286])] {
            j += radii.map { pt(angle, $0) }
        }
        return j
    }
}

/// Dark film, a faint body outline standing in for the person mask, and the bones.
struct XRaySnapshotView: View {
    let size: CGSize

    var body: some View {
        Canvas { context, _ in
            let film = Color(red: 0.01, green: 0.025, blue: 0.05)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(film))
            let tissue = Color(red: 0.126, green: 0.193, blue: 0.244)
            context.drawLayer { layer in
                layer.addFilter(.blur(radius: 14))
                var body = Path()
                body.addEllipse(in: CGRect(x: 340, y: 150, width: 220, height: 330))
                body.addRoundedRect(in: CGRect(x: 405, y: 430, width: 90, height: 160), cornerSize: CGSize(width: 30, height: 30))
                body.addRoundedRect(in: CGRect(x: 240, y: 540, width: 420, height: 560), cornerSize: CGSize(width: 90, height: 90))
                body.addRoundedRect(in: CGRect(x: 340, y: 1040, width: 100, height: 440), cornerSize: CGSize(width: 40, height: 40))
                body.addRoundedRect(in: CGRect(x: 460, y: 1040, width: 100, height: 440), cornerSize: CGSize(width: 40, height: 40))
                layer.fill(body, with: .color(tissue))
            }
            let ink = XRayBoneRenderer.ink(for: XRaySnapshot.sampleFrame, hands: [XRaySnapshot.sampleHand])
            XRayBoneRenderer.render(ink, in: context)
        }
    }
}
