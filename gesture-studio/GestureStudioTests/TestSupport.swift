import XCTest
@testable import GestureStudio

enum TestHands {
    static func track(
        id: Int,
        at point: Vec2,
        pinching: Bool = false,
        pinchStarted: Bool = false,
        pinchEnded: Bool = false,
        fourFinger: Bool = false,
        fourStarted: Bool = false,
        fourEnded: Bool = false,
        chirality: HandChirality = .right,
        prevIndex: Vec2? = nil,
        prevMiddle: Vec2? = nil
    ) -> HandTrack {
        let hand: ObservedHand
        if fourFinger {
            hand = HandFixtures.openHand(at: point, fourFinger: true, chirality: chirality)
        } else if pinching || pinchStarted {
            hand = HandFixtures.pinchingHand(at: point, chirality: chirality)
        } else {
            hand = HandFixtures.openHand(at: point, chirality: chirality)
        }
        return HandTrack(
            id: id,
            hand: hand,
            pinching: pinching || pinchStarted,
            pinchStarted: pinchStarted,
            pinchEnded: pinchEnded,
            pinchFill: (pinching || pinchStarted) ? 1 : 0,
            fourFingerPinching: fourFinger || fourStarted,
            fourFingerStarted: fourStarted,
            fourFingerEnded: fourEnded,
            fourFingerSpread: fourFinger || fourStarted ? 1.2 : 0,
            prevIndexTip: prevIndex,
            prevMiddleTip: prevMiddle
        )
    }

    static func frame(
        sequence: UInt64,
        tracks: [HandTrack],
        timestamp: TimeInterval = 0,
        size: Vec2 = Vec2(1280, 800)
    ) -> HandFrame {
        HandFrame(sequence: sequence, timestamp: timestamp, tracks: tracks, viewSize: size)
    }
}

extension XCTestCase {
    func assertNear(_ a: Double, _ b: Double, tol: Double = 1.0, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a, b, accuracy: tol, file: file, line: line)
    }
}
