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
        XCTAssertTrue(HandShape.isFist(Self.fist(at: Vec2(400, 400))))
        XCTAssertFalse(HandShape.isFist(HandFixtures.openHand(at: Vec2(400, 400))))
        XCTAssertFalse(HandShape.isFist(HandFixtures.pinchingHand(at: Vec2(400, 400))))
    }

    private func hold(_ g: inout GrabThrowTracker, from: Vec2, by delta: Vec2, overMs: Double, startMs: Double = 0,
                      wall: Vec2 = .zero, grow: Double = 1) -> [GrabEvent] {
        var out: [GrabEvent] = []
        let steps = 10
        for i in 0...steps {
            let f = Double(i) / Double(steps)
            var hand = Self.fist(at: from + delta * f)
            let s = 1 + (grow - 1) * f
            let c = hand.centroid
            hand.joints = hand.joints.map { c + ($0 - c) * s }
            hand.rawJoints = hand.joints
            out += g.update(tracks: [Self.track(hand)], nowMs: startMs + overMs * f, viewSize: Vec2(1280, 800), wallDirection: wall)
        }
        return out.filter { if case .move = $0 { return false } else { return true } }
    }

    func testFistGrabsThenFlickTowardTheWallThrows() {
        var g = GrabThrowTracker()
        // Hold still long enough to grab.
        var events = hold(&g, from: Vec2(600, 400), by: .zero, overMs: 200)
        XCTAssertEqual(events.count, 1)
        guard case .grab = events.first else { return XCTFail("grab first") }
        // Projector to the right: a fast flick right throws.
        events = hold(&g, from: Vec2(600, 400), by: Vec2(300, 20), overMs: 200, startMs: 233, wall: Vec2(1, 0))
        XCTAssertEqual(events, [.throwToWall])
    }

    func testPushingTheFistAtTheCameraThrowsAndOpeningItDrops() {
        var g = GrabThrowTracker()
        _ = hold(&g, from: Vec2(600, 400), by: .zero, overMs: 200)
        XCTAssertEqual(hold(&g, from: Vec2(600, 400), by: .zero, overMs: 250, startMs: 233, grow: 1.5), [.throwToWall])

        var h = GrabThrowTracker()
        _ = hold(&h, from: Vec2(600, 400), by: .zero, overMs: 200)
        XCTAssertEqual(hold(&h, from: Vec2(600, 400), by: Vec2(60, 0), overMs: 600, startMs: 233), [], "slow drift just carries the card")
        let out = h.update(tracks: [Self.track(HandFixtures.openHand(at: Vec2(660, 400)))], nowMs: 900, viewSize: Vec2(1280, 800))
        XCTAssertTrue(out.contains(.drop))
    }

    func testOpenPalmPushedAtTheCameraPullsBack() {
        var g = GrabThrowTracker()
        var out: [GrabEvent] = []
        for i in 0...10 {
            let s = 1 + 0.5 * Double(i) / 10
            let hand = HandFixtures.openHand(at: Vec2(640, 400), scale: s)
            out += g.update(tracks: [Self.track(hand)], nowMs: Double(i) * 30, viewSize: Vec2(1280, 800))
        }
        XCTAssertEqual(out, [.pullBack])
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
