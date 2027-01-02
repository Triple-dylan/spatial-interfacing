import XCTest
@testable import GestureStudio

final class XRayRigTests: XCTestCase {
    /// Face and shoulder points measured on a real camera frame (view points, 1285×800 view).
    static let realFrame: [String: Vec2] = [
        "eye_L": Vec2(598.5, 328.4),
        "eye_R": Vec2(504.0, 329.0),
        "mouth": Vec2(548.3, 428.8),
        "nose": Vec2(544.7, 382.4),
        "shoulder_L": Vec2(757.9, 561.3),
        "shoulder_R": Vec2(384.1, 581.3),
    ]

    static func atlas() throws -> XRayAtlas {
        let dir = try XCTUnwrap(XRayAtlas.bundledDirectory(), "X-ray pictures are bundled with the app")
        return try XRayAtlas.load(from: dir)
    }

    func testBonePicturesAreBundled() throws {
        let dir = try XCTUnwrap(XRayAtlas.bundledDirectory())
        let atlas = try XRayAtlas.load(from: dir)
        XCTAssertGreaterThanOrEqual(atlas.sprites.count, 30)
        XCTAssertTrue(atlas.attribution.contains("BodyParts3D"))
        for (key, s) in atlas.sprites {
            XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(s.file).path), key)
        }
        for key in ["thorax", "pelvis", "neck", "palm", "humerus_L", "forearm_R", "femur_L", "shin_R", "skull_p0", "index_d", "thumb_1"] {
            XCTAssertNotNil(atlas.sprites[key], key)
        }
    }

    func testTriangleFitIsExact() throws {
        let src = [Vec2(0, 0), Vec2(10, 0), Vec2(0, 10)]
        let dst = [Vec2(5, 5), Vec2(5, 25), Vec2(-15, 5)]
        let m = try XCTUnwrap(Affine2.fromTriangles(src, dst))
        for (s, d) in zip(src, dst) {
            assertNear(m.apply(s).x, d.x, tol: 1e-9)
            assertNear(m.apply(s).y, d.y, tol: 1e-9)
        }
    }

    func testBoneStretchesAlongButKeepsItsThickness() throws {
        // A 100 px bone picture fitted onto a 50 px (foreshortened) arm, at scale 1 across.
        let m = try XCTUnwrap(Affine2.bone(from: Vec2(0, 0), Vec2(0, 100), to: Vec2(200, 200), Vec2(200, 250), cross: 1, flip: false))
        assertNear(m.apply(Vec2(0, 100)).y, 250, tol: 1e-9)
        let side = m.apply(Vec2(10, 0))
        assertNear(abs(side.x - 200), 10, tol: 1e-9)
        assertNear(side.y, 200, tol: 1e-9)
    }

    func testSkullSitsOnTheEyesAndMouth() throws {
        let atlas = try Self.atlas()
        let placed = SkeletonRig.place(BodyLandmarks(points: Self.realFrame), atlas: atlas, viewSize: Vec2(1285, 800), previewMirrored: true)
        let skull = try XCTUnwrap(placed.first { $0.sprite.hasPrefix("skull_") })
        let s = try XCTUnwrap(atlas.sprites[skull.sprite])
        for k in ["eye_L", "eye_R", "mouth"] {
            let p = skull.transform.apply(try XCTUnwrap(s.anchor(k)))
            assertNear(p.x, Self.realFrame[k]!.x, tol: 0.01)
            assertNear(p.y, Self.realFrame[k]!.y, tol: 0.01)
        }
        // A face looking straight ahead gets the straight-on (or nearly) skull.
        XCTAssertLessThanOrEqual(abs(s.yaw ?? 99), 15)
        XCTAssertTrue(placed.contains { $0.sprite == "thorax" })
        XCTAssertTrue(placed.contains { $0.sprite == "neck" })
    }

    func testTurningTheHeadPicksATurnedSkull() throws {
        let atlas = try Self.atlas()
        var pts = Self.realFrame
        pts["nose"] = Vec2(pts["nose"]!.x + 55, pts["nose"]!.y)
        let right = SkeletonRig.place(BodyLandmarks(points: pts), atlas: atlas, viewSize: Vec2(1285, 800), previewMirrored: true)
        pts["nose"] = Vec2(Self.realFrame["nose"]!.x - 55, pts["nose"]!.y)
        let left = SkeletonRig.place(BodyLandmarks(points: pts), atlas: atlas, viewSize: Vec2(1285, 800), previewMirrored: true)
        let yawR = atlas.sprites[right.first { $0.sprite.hasPrefix("skull_") }!.sprite]!.yaw!
        let yawL = atlas.sprites[left.first { $0.sprite.hasPrefix("skull_") }!.sprite]!.yaw!
        XCTAssertGreaterThanOrEqual(abs(yawR), 15)
        XCTAssertGreaterThanOrEqual(abs(yawL), 15)
        XCTAssertLessThan(yawR * yawL, 0, "turning the other way picks the other side")
    }

    func testRibCageStaysUprightWhetherMirroredOrNot() throws {
        let atlas = try Self.atlas()
        for swap in [false, true] {
            var pts: [String: Vec2] = ["shoulder_L": Vec2(760, 560), "shoulder_R": Vec2(380, 580)]
            if swap { pts = ["shoulder_L": Vec2(380, 580), "shoulder_R": Vec2(760, 560)] }
            let placed = SkeletonRig.place(BodyLandmarks(points: pts), atlas: atlas, viewSize: Vec2(1285, 800), previewMirrored: true)
            let thorax = try XCTUnwrap(placed.first { $0.sprite == "thorax" })
            XCTAssertGreaterThan(thorax.transform.applyLinear(Vec2(0, 1)).y, 0, "down on the picture is down on screen")
            let c7 = thorax.transform.apply(try XCTUnwrap(atlas.sprites["thorax"]!.anchor("c7")))
            XCTAssertLessThan(c7.y, 580, "neck base sits above the shoulder line")
            assertNear(c7.x, 570, tol: 40)
        }
    }

    func testArmHangingOutOfThePictureStillGetsItsUpperArm() throws {
        let atlas = try Self.atlas()
        let placed = SkeletonRig.place(BodyLandmarks(points: Self.realFrame), atlas: atlas, viewSize: Vec2(1285, 800), previewMirrored: true)
        XCTAssertTrue(placed.contains { $0.sprite == "humerus_L" })
        XCTAssertTrue(placed.contains { $0.sprite == "humerus_R" })
        XCTAssertFalse(placed.contains { $0.sprite.hasPrefix("forearm") }, "no guessing further than the shoulder")
    }

    func testAHandGetsAPalmAndAllFifteenFingerBones() throws {
        let atlas = try Self.atlas()
        let hand = HandFixtures.openHand(at: Vec2(600, 400))
        let placed = SkeletonRig.place(BodyLandmarks(hands: [hand.joints], handPresence: [1]), atlas: atlas,
                                       viewSize: Vec2(1280, 800), previewMirrored: true)
        XCTAssertEqual(placed.filter { $0.sprite == "palm" }.count, 1)
        let fingers = placed.filter { ["thumb", "index", "middle", "ring", "little"].contains(where: $0.sprite.hasPrefix) }
        XCTAssertEqual(fingers.count, 15, "thumb metacarpal plus 14 finger bones")
        // Each finger bone starts on its joint.
        let indexP = try XCTUnwrap(placed.first { $0.sprite == "index_p" })
        let start = indexP.transform.apply(try XCTUnwrap(atlas.sprites["index_p"]!.anchor("index_mcp")))
        assertNear(start.x, hand.joints[JointIndex.indexMCP.rawValue].x, tol: 0.01)
        assertNear(start.y, hand.joints[JointIndex.indexMCP.rawValue].y, tol: 0.01)
    }

    func testPointsFadeInAndOutInsteadOfPopping() {
        let s = LandmarkSmoother()
        var out = s.update(["mouth": Vec2(10, 10)], t: 0)
        XCTAssertLessThan(out.presence["mouth"]!, 1)
        for i in 1...10 { out = s.update(["mouth": Vec2(10, 10)], t: Double(i) * 0.033) }
        assertNear(out.presence["mouth"]!, 1, tol: 1e-9)
        out = s.update([:], t: 0.5)
        XCTAssertNotNil(out.points["mouth"], "held briefly when it blinks out")
        for i in 1...30 { out = s.update([:], t: 0.5 + Double(i) * 0.033) }
        XCTAssertNil(out.points["mouth"], "gone once it stays lost")
    }
}

final class XRayWindowTests: XCTestCase {
    func testXRayButtonOpensAndClosesTheWindow() {
        var session = StudioSession(viewSize: Vec2(1280, 800))
        XCTAssertTrue(BoardLayout.buttons().contains { $0.action == .toggleXRay })
        XCTAssertEqual(session.perform(.toggleXRay), [.xrayOpened])
        XCTAssertTrue(session.xray.isOpen)
        XCTAssertTrue(session.targets.contains { $0.action == .closeXRay })
        XCTAssertEqual(session.perform(.closeXRay), [.xrayClosed])
        XCTAssertFalse(session.xray.isOpen)
        XCTAssertFalse(session.targets.contains { $0.action == .closeXRay })
    }

    func testPinchInsideMovesTheWindowAndMakesNoString() {
        var session = StudioSession(viewSize: Vec2(1280, 800))
        _ = session.perform(.toggleXRay)
        let start = session.xray.rect
        let grabAt = start.center
        var t = 0.0
        _ = session.processFresh(TestHands.frame(sequence: 1, tracks: [TestHands.track(id: 1, at: grabAt, pinchStarted: true)], timestamp: t))
        for i in 1...10 {
            t += 0.033
            _ = session.processFresh(TestHands.frame(sequence: UInt64(1 + i), tracks: [
                TestHands.track(id: 1, at: grabAt + Vec2(Double(i) * 10, 0), pinching: true),
            ], timestamp: t))
        }
        assertNear(session.xray.rect.x, start.x + 100, tol: 1)
        assertNear(session.xray.rect.w, start.w, tol: 1e-9)
        _ = session.processFresh(TestHands.frame(sequence: 20, tracks: [TestHands.track(id: 1, at: grabAt + Vec2(100, 0), pinchEnded: true)], timestamp: t + 0.033))
        XCTAssertTrue(session.strings.strings.isEmpty)
        XCTAssertNil(session.strings.draft)
    }

    func testPinchOnACornerResizesTheWindow() {
        var session = StudioSession(viewSize: Vec2(1280, 800))
        _ = session.perform(.toggleXRay)
        let r = session.xray.rect
        let corner = Vec2(r.maxX, r.maxY)
        _ = session.processFresh(TestHands.frame(sequence: 1, tracks: [TestHands.track(id: 1, at: corner, pinchStarted: true)], timestamp: 0))
        _ = session.processFresh(TestHands.frame(sequence: 2, tracks: [TestHands.track(id: 1, at: corner - Vec2(80, 60), pinching: true)], timestamp: 0.033))
        assertNear(session.xray.rect.w, r.w - 80, tol: 1)
        assertNear(session.xray.rect.h, r.h - 60, tol: 1)
        assertNear(session.xray.rect.x, r.x, tol: 1e-9)
    }
}
