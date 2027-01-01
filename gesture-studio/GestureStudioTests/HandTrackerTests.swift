import XCTest
@testable import GestureStudio

final class HandTrackerTests: XCTestCase {
    func testStableIDsSurviveOrderSwap() {
        var tracker = HandTracker()
        let right = HandFixtures.openHand(at: Vec2(300, 400), chirality: .right)
        let left = HandFixtures.openHand(at: Vec2(900, 400), chirality: .left)

        let t1 = tracker.update(observations: [right, left], sequence: 1, timestamp: 0.0, dt: 1.0 / 60.0)
        XCTAssertEqual(t1.count, 2)
        let idRight = t1.first(where: { $0.hand.chirality == .right })!.id
        let idLeft = t1.first(where: { $0.hand.chirality == .left })!.id
        XCTAssertNotEqual(idRight, idLeft)

        // Swap observation order.
        let t2 = tracker.update(observations: [left, right], sequence: 2, timestamp: 1.0 / 60.0, dt: 1.0 / 60.0)
        XCTAssertEqual(t2.count, 2)
        XCTAssertEqual(t2.first(where: { $0.hand.chirality == .right })?.id, idRight)
        XCTAssertEqual(t2.first(where: { $0.hand.chirality == .left })?.id, idLeft)
    }

    func testChiralityTiebreakWhenPositionsAmbiguous() {
        var tracker = HandTracker(matchGate: 200)
        let a = HandFixtures.openHand(at: Vec2(500, 400), chirality: .right)
        let b = HandFixtures.openHand(at: Vec2(520, 410), chirality: .left)
        let t1 = tracker.update(observations: [a, b], sequence: 1, timestamp: 0, dt: 1.0 / 60.0)
        let idRight = t1.first(where: { $0.hand.chirality == .right })!.id

        // Move both near previous right position but keep chirality.
        let a2 = HandFixtures.openHand(at: Vec2(505, 402), chirality: .right)
        let b2 = HandFixtures.openHand(at: Vec2(508, 405), chirality: .left)
        let t2 = tracker.update(observations: [b2, a2], sequence: 2, timestamp: 0.02, dt: 0.02)
        XCTAssertEqual(t2.first(where: { $0.hand.chirality == .right })?.id, idRight)
    }

    func testDropoutHoldKeepsTrackAbout150ms() {
        var tracker = HandTracker(holdMs: 150)
        let hand = HandFixtures.openHand(at: Vec2(400, 300))
        let t1 = tracker.update(observations: [hand], sequence: 1, timestamp: 0, dt: 1.0 / 60.0)
        let id = t1[0].id

        // Missing for ~100 ms — still held.
        let t2 = tracker.update(observations: [], sequence: 2, timestamp: 0.1, dt: 0.1)
        XCTAssertEqual(t2.count, 1)
        XCTAssertEqual(t2[0].id, id)
        XCTAssertGreaterThan(t2[0].missingMs, 0)

        // Missing past hold — gone.
        let t3 = tracker.update(observations: [], sequence: 3, timestamp: 0.2, dt: 0.1)
        XCTAssertTrue(t3.isEmpty)
    }

    func testDroppedHandCoastsAlongItsMotion() {
        var tracker = HandTracker()
        let a = HandFixtures.openHand(at: Vec2(400, 300))
        let b = HandFixtures.openHand(at: Vec2(430, 300))
        _ = tracker.update(observations: [a], sequence: 1, timestamp: 0, dt: 1.0 / 30.0)
        let seen = tracker.update(observations: [b], sequence: 2, timestamp: 1.0 / 30.0, dt: 1.0 / 30.0)
        let x0 = seen[0].hand.centroid.x
        let lost = tracker.update(observations: [], sequence: 3, timestamp: 2.0 / 30.0, dt: 1.0 / 30.0)
        XCTAssertEqual(lost.count, 1, "hand is kept through a dropped frame")
        XCTAssertGreaterThan(lost[0].hand.centroid.x, x0, "and keeps moving the way it was going")
    }

    func testSmoothingUsesRealTimeNotFrameCount() {
        // Uneven frame timing must not make the smoothed point run backward.
        var tracker = HandTracker()
        var t = 0.0
        var lastX = -Double.infinity
        for (i, dt) in [0.033, 0.02, 0.05, 0.016, 0.04, 0.033].enumerated() {
            t += dt
            let hand = HandFixtures.openHand(at: Vec2(300 + Double(i) * 20, 300))
            let tracks = tracker.update(observations: [hand], sequence: UInt64(i + 1), timestamp: t, dt: dt)
            let x = tracks[0].hand.joints[JointIndex.wrist.rawValue].x
            XCTAssertGreaterThanOrEqual(x, lastX - 0.001)
            lastX = x
        }
    }

    func testPinchStateAttachesToTrackIDNotArrayIndex() {
        var tracker = HandTracker()
        let pinched = HandFixtures.pinchingHand(at: Vec2(400, 400), chirality: .right)
        let open = HandFixtures.openHand(at: Vec2(800, 400), chirality: .left)
        // 3-frame engage before pinch commits.
        _ = tracker.update(observations: [pinched, open], sequence: 1, timestamp: 0, dt: 0.05)
        _ = tracker.update(observations: [pinched, open], sequence: 2, timestamp: 0.05, dt: 0.05)
        _ = tracker.update(observations: [pinched, open], sequence: 3, timestamp: 0.10, dt: 0.05)
        // Keep pinching on right, swap order.
        let t2 = tracker.update(observations: [open, pinched], sequence: 4, timestamp: 0.15, dt: 0.05)
        let right = t2.first(where: { $0.hand.chirality == .right })!
        XCTAssertTrue(right.pinching)
        let left = t2.first(where: { $0.hand.chirality == .left })!
        XCTAssertFalse(left.pinching)
    }
}
