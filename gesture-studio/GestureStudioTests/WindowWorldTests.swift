import XCTest
@testable import GestureStudio

final class WindowWorldTests: XCTestCase {
    func testFourFingerCreateGrowsAndLocks() {
        var world = WindowWorld()
        let start = TestHands.track(id: 1, at: Vec2(400, 300), fourFinger: true, fourStarted: true)
        _ = world.update(tracks: [start], nowMs: 0)
        XCTAssertNotNil(world.draft)
        let w0 = world.draft!.rect.w

        // Spread tips — rebuild a wider four-finger hand.
        var spreadHand = HandFixtures.openHand(at: Vec2(400, 300), fourFinger: true)
        spreadHand.rawJoints[4] = Vec2(340, 240)
        spreadHand.rawJoints[8] = Vec2(460, 240)
        spreadHand.rawJoints[12] = Vec2(460, 360)
        spreadHand.rawJoints[16] = Vec2(340, 360)
        spreadHand.joints = spreadHand.rawJoints
        var spread = HandTrack(
            id: 1,
            hand: spreadHand,
            fourFingerPinching: true,
            fourFingerSpread: GestureClassifier.fourFingerSpread(joints: spreadHand.rawJoints)
        )
        _ = world.update(tracks: [spread], nowMs: 50)
        XCTAssertNotNil(world.draft)
        XCTAssertGreaterThan(world.draft!.rect.w, w0)

        // Stop growing for 300 ms → lock.
        let events = world.update(tracks: [spread], nowMs: 400)
        XCTAssertNil(world.draft)
        XCTAssertEqual(world.windows.count, 1)
        XCTAssertGreaterThanOrEqual(world.windows[0].rect.w, 64)
        XCTAssertGreaterThanOrEqual(world.windows[0].rect.h, 64)
        XCTAssertTrue(events.contains { if case .windowLocked = $0 { return true }; return false })
    }

    func testTwoHandJoinWithin250msNotSameFrame() {
        var world = WindowWorld()
        world.windows = [XRayWindowModel(id: 1, rect: CGRectLike(x: 300, y: 200, w: 200, h: 200))]

        // First hand pinches near NW corner.
        let first = TestHands.track(id: 1, at: Vec2(305, 205), pinching: true, pinchStarted: true)
        _ = world.update(tracks: [first], nowMs: 0)
        XCTAssertNotNil(world.edit)
        XCTAssertNil(world.edit?.trackIDs)

        // 100 ms later second hand pinches near SE — join for opposite-corner stretch.
        let stillFirst = TestHands.track(id: 1, at: Vec2(305, 205), pinching: true)
        let second = TestHands.track(id: 2, at: Vec2(490, 390), pinching: true, pinchStarted: true)
        _ = world.update(tracks: [stillFirst, second], nowMs: 100)
        XCTAssertEqual(world.edit?.trackIDs?.count, 2)
        XCTAssertEqual(world.edit?.mode, .resize)

        let stretched = world.update(
            tracks: [
                TestHands.track(id: 1, at: Vec2(250, 150), pinching: true),
                TestHands.track(id: 2, at: Vec2(700, 500), pinching: true),
            ],
            nowMs: 120
        )
        _ = stretched
        let rect = world.windows[0].rect
        XCTAssertGreaterThan(rect.w, 200)
        XCTAssertGreaterThan(rect.h, 200)
        let aspect = rect.w / rect.h
        XCTAssertNotEqual(aspect, 1.0, accuracy: 0.05)
    }

    func testPeerDropoutKeepsOtherHandGrab() {
        var world = WindowWorld()
        world.windows = [XRayWindowModel(id: 5, rect: CGRectLike(x: 400, y: 300, w: 180, h: 140))]
        let cx = world.windows[0].center

        let a = TestHands.track(id: 1, at: cx, pinching: true, pinchStarted: true)
        let b = TestHands.track(id: 2, at: Vec2(100, 100))
        _ = world.update(tracks: [a, b], nowMs: 0)
        XCTAssertEqual(world.edit?.trackID, 1)

        // Hand B leaves the frame; A keeps pinching and moving.
        let moved = TestHands.track(id: 1, at: cx + Vec2(100, 50), pinching: true)
        _ = world.update(tracks: [moved], nowMs: 16)
        XCTAssertNotNil(world.edit, "surviving hand grab must not reset when peer leaves")
        XCTAssertEqual(world.edit?.trackID, 1)
        assertNear(world.windows[0].rect.x, 400 + 100, tol: 3)
        assertNear(world.windows[0].rect.y, 300 + 50, tol: 3)
    }

    func testMoveResizeAndTrashDelete() {
        var world = WindowWorld()
        world.windows = [XRayWindowModel(id: 2, rect: CGRectLike(x: 300, y: 200, w: 200, h: 200))]
        let cx = world.windows[0].center

        _ = world.update(
            tracks: [TestHands.track(id: 1, at: cx, pinching: true, pinchStarted: true)],
            nowMs: 0
        )
        XCTAssertEqual(world.edit?.mode, .move)
        _ = world.update(
            tracks: [TestHands.track(id: 1, at: cx + Vec2(100, 50), pinching: true)],
            nowMs: 16
        )
        assertNear(world.windows[0].center.x, cx.x + 100, tol: 3)
        _ = world.update(
            tracks: [TestHands.track(id: 1, at: cx + Vec2(100, 50), pinchEnded: true)],
            nowMs: 32
        )
        XCTAssertNil(world.edit)

        let se = Vec2(world.windows[0].rect.maxX, world.windows[0].rect.maxY)
        let beforeW = world.windows[0].rect.w
        _ = world.update(
            tracks: [TestHands.track(id: 1, at: se, pinching: true, pinchStarted: true)],
            nowMs: 48
        )
        XCTAssertEqual(world.edit?.mode, .resize)
        _ = world.update(
            tracks: [TestHands.track(id: 1, at: se + Vec2(80, 60), pinching: true)],
            nowMs: 64
        )
        XCTAssertGreaterThan(world.windows[0].rect.w, beforeW)
        _ = world.update(
            tracks: [TestHands.track(id: 1, at: se + Vec2(80, 60), pinchEnded: true)],
            nowMs: 80
        )

        // Delete via trash.
        let c2 = world.windows[0].center
        _ = world.update(
            tracks: [TestHands.track(id: 1, at: c2, pinching: true, pinchStarted: true)],
            nowMs: 100
        )
        _ = world.update(
            tracks: [TestHands.track(id: 1, at: Vec2(1240, 760), pinching: true)],
            nowMs: 116
        )
        XCTAssertTrue(world.trashHot)
        let events = world.update(
            tracks: [TestHands.track(id: 1, at: Vec2(1240, 760), pinchEnded: true)],
            nowMs: 132
        )
        XCTAssertTrue(world.windows.isEmpty)
        XCTAssertTrue(events.contains { if case .windowDeleted = $0 { return true }; return false })
    }
}
