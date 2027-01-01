import XCTest
@testable import GestureStudio

final class StringWorldTests: XCTestCase {
    func testCreateStringStretchAndCommit() {
        var world = StringWorld()
        let start = TestHands.track(id: 1, at: Vec2(200, 400), pinching: true, pinchStarted: true)
        _ = world.update(tracks: [start], nowMs: 0)
        XCTAssertNotNil(world.draft)
        assertNear(world.draft!.a.x, 200, tol: 1)

        let stretch = TestHands.track(id: 1, at: Vec2(500, 420), pinching: true)
        _ = world.update(tracks: [stretch], nowMs: 16)
        XCTAssertNotNil(world.draft)
        XCTAssertFalse(world.liveNote.isEmpty)
        assertNear(world.draft!.b.x, 500, tol: 2)

        let release = TestHands.track(id: 1, at: Vec2(500, 420), pinchEnded: true)
        let events = world.update(tracks: [release], nowMs: 32)
        XCTAssertNil(world.draft)
        XCTAssertEqual(world.strings.count, 1)
        XCTAssertGreaterThan(world.strings[0].length, 80)
        XCTAssertFalse(world.hintVisible)
        XCTAssertTrue(events.contains {
            if case let .stringCommitted(id, length, _) = $0 {
                return id == world.strings[0].id && length > 80
            }
            return false
        })
    }

    func testDiscardStringBelowMinLength() {
        var world = StringWorld()
        world.minStringLen = 80
        _ = world.update(
            tracks: [TestHands.track(id: 1, at: Vec2(400, 400), pinching: true, pinchStarted: true)],
            nowMs: 0
        )
        _ = world.update(
            tracks: [TestHands.track(id: 1, at: Vec2(430, 400), pinching: true)],
            nowMs: 16
        )
        let events = world.update(
            tracks: [TestHands.track(id: 1, at: Vec2(430, 400), pinchEnded: true)],
            nowMs: 32
        )
        XCTAssertNil(world.draft)
        XCTAssertTrue(world.strings.isEmpty)
        XCTAssertFalse(events.contains { if case .stringCommitted = $0 { return true }; return false })
    }

    func testGrabEndpointMoveAndDeleteViaTrash() {
        var world = StringWorld()
        world.strings = [HarpString(id: 3, a: Vec2(200, 200), b: Vec2(500, 200), freq: 440, noteName: "A4")]

        let grabB = TestHands.track(id: 1, at: Vec2(500, 200), pinching: true, pinchStarted: true)
        _ = world.update(tracks: [grabB], nowMs: 0)
        XCTAssertEqual(world.edit?.mode, .b)

        let drag = TestHands.track(id: 1, at: Vec2(650, 260), pinching: true)
        _ = world.update(tracks: [drag], nowMs: 16)
        assertNear(world.strings[0].b.x, 650, tol: 2)
        assertNear(world.strings[0].b.y, 260, tol: 2)
        XCTAssertFalse(world.liveNote.isEmpty)

        _ = world.update(tracks: [TestHands.track(id: 1, at: Vec2(650, 260), pinchEnded: true)], nowMs: 32)
        XCTAssertNil(world.edit)

        let mid = world.strings[0].mid
        _ = world.update(
            tracks: [TestHands.track(id: 1, at: mid, pinching: true, pinchStarted: true)],
            nowMs: 48
        )
        XCTAssertEqual(world.edit?.mode, .move)
        let before = world.strings[0].a
        _ = world.update(
            tracks: [TestHands.track(id: 1, at: mid + Vec2(80, 40), pinching: true)],
            nowMs: 64
        )
        XCTAssertNotEqual(world.strings[0].a, before)
        assertNear(world.strings[0].a.x, before.x + 80, tol: 3)

        _ = world.update(
            tracks: [TestHands.track(id: 1, at: Vec2(1240, 760), pinching: true)],
            nowMs: 80
        )
        XCTAssertTrue(world.trashHot)
        let events = world.update(
            tracks: [TestHands.track(id: 1, at: Vec2(1240, 760), pinchEnded: true)],
            nowMs: 96
        )
        XCTAssertTrue(world.strings.isEmpty)
        XCTAssertTrue(events.contains { if case .stringDeleted = $0 { return true }; return false })
    }

    func testPluckCrossingOpenHandAndDebounce() {
        var world = StringWorld()
        world.strings = [HarpString(id: 9, a: Vec2(400, 100), b: Vec2(400, 700), freq: 261.63, noteName: "C4")]

        var open = TestHands.track(id: 2, at: Vec2(350, 400), prevIndex: Vec2(350, 400))
        var joints = open.hand.rawJoints
        joints[JointIndex.indexTip.rawValue] = Vec2(450, 400)
        open.hand.rawJoints = joints
        open.hand.joints = joints

        let events = world.update(tracks: [open], nowMs: 100)
        let plucks = events.filter { if case .pluck = $0 { return true }; return false }
        XCTAssertEqual(plucks.count, 1)
        XCTAssertEqual(world.strings[0].flash, 1.0, accuracy: 0.001)

        // Same tip/string within debounce window — no second pluck.
        let again = world.update(tracks: [open], nowMs: 110)
        XCTAssertFalse(again.contains { if case .pluck = $0 { return true }; return false })

        // Pinching hand must not pluck.
        var pinched = TestHands.track(
            id: 3, at: Vec2(350, 400), pinching: true, prevIndex: Vec2(350, 400)
        )
        var pj = pinched.hand.rawJoints
        pj[JointIndex.indexTip.rawValue] = Vec2(450, 400)
        pinched.hand.rawJoints = pj
        let noPluck = world.update(tracks: [pinched], nowMs: 500)
        XCTAssertFalse(noPluck.contains { if case .pluck = $0 { return true }; return false })
    }

    func testStrumVibratesStringWithVelocity() {
        var world = StringWorld()
        world.strings = [HarpString(id: 4, a: Vec2(600, 100), b: Vec2(600, 700), freq: 329.63, noteName: "E4")]
        _ = world.update(tracks: [], nowMs: 0)

        // Ring fingertip sweeps across the string between two frames 33 ms apart.
        var open = TestHands.track(id: 5, at: Vec2(500, 300))
        var joints = open.hand.rawJoints
        joints[JointIndex.ringTip.rawValue] = Vec2(660, 300)
        open.hand.rawJoints = joints
        open.hand.joints = joints
        open.prevRingTip = Vec2(560, 300)

        let events = world.update(tracks: [open], nowMs: 33)
        let plucks = events.compactMap { event -> (TipKind, Double)? in
            if case let .pluck(_, _, _, tip, velocity) = event { return (tip, velocity) }
            return nil
        }
        XCTAssertTrue(plucks.contains { $0.0 == .ring }, "ring finger should pluck")
        XCTAssertGreaterThan(plucks.first { $0.0 == .ring }?.1 ?? 0, 0.5, "fast sweep is a hard pluck")
        XCTAssertGreaterThan(world.strings[0].vibration.amplitude, 10)

        world.stepPhysics(dt: 1.0 / 60.0)
        XCTAssertGreaterThan(world.strings[0].vibration.amplitude, 1)
    }

    func testNoteChangeFlagsColorPop() {
        var s = HarpString(id: 1, a: Vec2(100, 100), b: Vec2(300, 100), freq: 0, noteName: "")
        s.retune(scale: .pentatonic, viewWidth: 1280, viewHeight: 800)
        XCTAssertEqual(s.notePop, 1)
        s.notePop = 0
        s.retune(scale: .pentatonic, viewWidth: 1280, viewHeight: 800)
        XCTAssertEqual(s.notePop, 0, "same note, no pop")
    }

    func testPeerHandDropoutDoesNotResetHeldStringGrab() {
        var world = StringWorld()
        world.strings = [HarpString(id: 1, a: Vec2(200, 200), b: Vec2(500, 200), freq: 440, noteName: "A4")]

        let grabber = TestHands.track(id: 10, at: Vec2(500, 200), pinching: true, pinchStarted: true)
        let other = TestHands.track(id: 11, at: Vec2(800, 500))
        _ = world.update(tracks: [grabber, other], nowMs: 0)
        XCTAssertEqual(world.edit?.trackID, 10)

        // Other hand leaves; grabber still pinching.
        let still = TestHands.track(id: 10, at: Vec2(560, 210), pinching: true)
        _ = world.update(tracks: [still], nowMs: 16)
        XCTAssertNotNil(world.edit)
        XCTAssertEqual(world.edit?.trackID, 10)
        assertNear(world.strings[0].b.x, 560, tol: 2)
    }
}
