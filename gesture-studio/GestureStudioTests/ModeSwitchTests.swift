import XCTest
@testable import GestureStudio

final class ModeSwitchTests: XCTestCase {
    /// Index and middle up in a V, ring and little folded.
    static func peace(at p: Vec2) -> ObservedHand {
        var j = [Vec2](repeating: p, count: 21)
        j[0] = p + Vec2(0, 60)
        // index
        j[5] = p + Vec2(-14, -30); j[6] = p + Vec2(-24, -70); j[7] = p + Vec2(-30, -95); j[8] = p + Vec2(-36, -120)
        // middle
        j[9] = p + Vec2(4, -32); j[10] = p + Vec2(12, -74); j[11] = p + Vec2(18, -100); j[12] = p + Vec2(24, -126)
        // ring and little folded back toward the palm
        j[13] = p + Vec2(18, -28); j[14] = p + Vec2(22, -55); j[15] = p + Vec2(20, -35); j[16] = p + Vec2(16, -12)
        j[17] = p + Vec2(30, -20); j[18] = p + Vec2(34, -42); j[19] = p + Vec2(31, -26); j[20] = p + Vec2(26, -8)
        j[1] = p + Vec2(-30, 40); j[2] = p + Vec2(-34, 18); j[3] = p + Vec2(-20, 2); j[4] = p + Vec2(0, -5)
        return ObservedHand(joints: j)
    }

    func testPeaceSignIsRecognisedAndOtherHandsAreNot() {
        XCTAssertTrue(PeaceSignSwitch.isPeaceSign(Self.peace(at: Vec2(500, 400))))
        XCTAssertFalse(PeaceSignSwitch.isPeaceSign(HandFixtures.openHand(at: Vec2(500, 400))))
        XCTAssertFalse(PeaceSignSwitch.isPeaceSign(WallThrowTests.fist(at: Vec2(500, 400))))
    }

    func testHoldingAPeaceSignForASecondSwitchesOnce() {
        var s = PeaceSignSwitch()
        var fired = 0
        for i in 0...60 {
            if s.update(tracks: [HandTrack(id: 1, hand: Self.peace(at: Vec2(500, 400)))], nowMs: Double(i) * 33) { fired += 1 }
        }
        XCTAssertEqual(fired, 1, "one switch per hold, however long it's held")
    }

    func testAShortPeaceSignDoesNothing() {
        var s = PeaceSignSwitch()
        for i in 0...20 {
            XCTAssertFalse(s.update(tracks: [HandTrack(id: 1, hand: Self.peace(at: Vec2(500, 400)))], nowMs: Double(i) * 33))
        }
        XCTAssertFalse(s.update(tracks: [HandTrack(id: 1, hand: HandFixtures.openHand(at: Vec2(500, 400)))], nowMs: 700))
        XCTAssertEqual(s.progress, 0)
    }

    func testPeaceSignSwitchesTheSessionToControlAndBack() {
        var session = StudioSession(viewSize: Vec2(1280, 800))
        XCTAssertEqual(session.mode, .studio, "starts in Studio")
        var events: [GestureEvent] = []
        var seq: UInt64 = 0
        func hold(from t0: Double) {
            for i in 0...36 {
                seq += 1
                events += session.processFresh(TestHands.frame(sequence: seq, tracks: [HandTrack(id: 1, hand: Self.peace(at: Vec2(600, 400)))],
                                                               timestamp: (t0 + Double(i) * 33) / 1000))
            }
            seq += 1
            events += session.processFresh(TestHands.frame(sequence: seq, tracks: [], timestamp: (t0 + 1300) / 1000))
        }
        hold(from: 0)
        XCTAssertEqual(session.mode, .control)
        hold(from: 3000)
        XCTAssertEqual(session.mode, .studio)
        XCTAssertEqual(events.filter { if case .cursorMode = $0 { return true } else { return false } }, [.cursorMode(true), .cursorMode(false)])
    }

    func testStudioModeNeverGrabsWindows() {
        var session = StudioSession(viewSize: Vec2(1280, 800))
        var events: [GestureEvent] = []
        for i in 0..<20 {
            events += session.processFresh(TestHands.frame(sequence: UInt64(i + 1), tracks: [HandTrack(id: 1, hand: WallThrowTests.fist(at: Vec2(600, 600 - Double(i) * 30)))],
                                                           timestamp: Double(i) * 0.03))
        }
        XCTAssertFalse(events.contains { if case .grabWindow = $0 { return true } else { return false } })
    }
}
