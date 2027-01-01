import XCTest
@testable import GestureStudio

final class JointExtrapolationTests: XCTestCase {
    func testExtrapolatesWithin50ms() {
        let ex = JointExtrapolation(maxLeadMs: 50)
        let prev = Vec2(0, 0)
        let curr = Vec2(100, 0)
        // 10 ms between samples → 10 px/ms. Lead 20 ms → +200.
        let out = ex.extrapolate(
            prev: prev,
            curr: curr,
            prevTime: 1.00,
            currTime: 1.01,
            now: 1.03
        )
        assertNear(out.x, 300, tol: 0.5)
        assertNear(out.y, 0, tol: 0.01)
    }

    func testCapsLeadAtMax() {
        let ex = JointExtrapolation(maxLeadMs: 50)
        let out = ex.extrapolate(
            prev: Vec2(0, 0),
            curr: Vec2(100, 0),
            prevTime: 0,
            currTime: 0.01,
            now: 1.0 // huge lead, capped at 50 ms
        )
        // 100/0.01 = 10000 px/s * 0.05 = 500
        assertNear(out.x, 600, tol: 1)
    }
}
