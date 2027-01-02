import XCTest
@testable import GestureStudio

final class WallThrowTests: XCTestCase {
    /// A closed fist around `p`: fingertips curled back toward the palm.
    static func fist(at p: Vec2) -> ObservedHand {
        var j = [Vec2](repeating: p, count: 21)
        j[0] = p + Vec2(0, 60)                        // wrist
        let xs: [Double] = [-24, -8, 8, 24]
        for (f, x) in xs.enumerated() {
            let mcp = 5 + f * 4
            j[mcp] = p + Vec2(x, -40)                 // knuckle
            j[mcp + 1] = p + Vec2(x, -70)             // middle joint, furthest out
            j[mcp + 2] = p + Vec2(x, -45)             // curling back
            j[mcp + 3] = p + Vec2(x, -20)             // fingertip tucked in
        }
        j[1] = p + Vec2(-30, 40); j[2] = p + Vec2(-36, 15); j[3] = p + Vec2(-28, -5); j[4] = p + Vec2(-15, -10)
        return ObservedHand(joints: j)
    }

    static func track(_ hand: ObservedHand, id: Int = 1) -> HandTrack {
        HandTrack(id: id, hand: hand)
    }

    func testFistIsRecognisedAndOpenHandIsNot() {
        XCTAssertTrue(FistThrowDetector.isFist(Self.fist(at: Vec2(400, 400))))
        XCTAssertFalse(FistThrowDetector.isFist(HandFixtures.openHand(at: Vec2(400, 400))))
        XCTAssertFalse(FistThrowDetector.isFist(HandFixtures.pinchingHand(at: Vec2(400, 400))))
    }

    private func swipe(_ d: inout FistThrowDetector, from: Vec2, by delta: Vec2, overMs: Double, startMs: Double = 0) -> [WallGesture] {
        var out: [WallGesture] = []
        let steps = 10
        for i in 0...steps {
            let t = startMs + overMs * Double(i) / Double(steps)
            let p = from + delta * (Double(i) / Double(steps))
            out += d.update(tracks: [Self.track(Self.fist(at: p))], nowMs: t, viewSize: Vec2(1280, 800)).gestures
        }
        return out
    }

    func testFistSwipeUpThrowsOnceAndDownBringsBack() {
        var d = FistThrowDetector()
        XCTAssertEqual(swipe(&d, from: Vec2(600, 600), by: Vec2(0, -250), overMs: 300), [.throwToWall])
        // Hand opens, then a fist swipes down after the quiet time.
        _ = d.update(tracks: [Self.track(HandFixtures.openHand(at: Vec2(600, 350)))], nowMs: 1400, viewSize: Vec2(1280, 800))
        XCTAssertEqual(swipe(&d, from: Vec2(600, 300), by: Vec2(0, 250), overMs: 300, startMs: 1500), [.bringBack])
    }

    func testSlowDriftAndSidewaysSwipeDoNothing() {
        var d = FistThrowDetector()
        XCTAssertEqual(swipe(&d, from: Vec2(600, 600), by: Vec2(0, -250), overMs: 3000), [], "too slow")
        var e = FistThrowDetector()
        XCTAssertEqual(swipe(&e, from: Vec2(300, 400), by: Vec2(400, -150), overMs: 300), [], "mostly sideways")
    }

    func testAFistNeverDrawsAString() {
        var session = StudioSession(viewSize: Vec2(1280, 800))
        var t = 0.0
        for i in 0..<12 {
            var tr = Self.track(Self.fist(at: Vec2(600, 600 - Double(i) * 25)))
            tr.pinching = true
            tr.pinchStarted = i == 0
            _ = session.processFresh(TestHands.frame(sequence: UInt64(i + 1), tracks: [tr], timestamp: t))
            t += 0.03
        }
        XCTAssertNil(session.strings.draft)
        XCTAssertTrue(session.strings.strings.isEmpty)
    }

    func testWallScreenAndCoordinates() {
        let main = WallGeometry.Rect(x: 0, y: 0, w: 1512, h: 982)
        let projector = WallGeometry.Rect(x: 1512, y: -98, w: 1920, h: 1080)
        XCTAssertNil(WallGeometry.wallScreenIndex([main]))
        XCTAssertEqual(WallGeometry.wallScreenIndex([main, projector]), 1)
        let ax = WallGeometry.accessibilityRect(projector, primaryHeight: 982)
        XCTAssertEqual(ax, WallGeometry.Rect(x: 1512, y: 0, w: 1920, h: 1080))
        let home = WallGeometry.homeRect(on: main)
        XCTAssertEqual(home.w, 1512 * 0.7, accuracy: 1e-9)
        XCTAssertEqual(home.x + home.w / 2, 756, accuracy: 1e-9)
    }
}
