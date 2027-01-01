import XCTest
@testable import GestureStudio

final class GestureClassifierTests: XCTestCase {
    func testPinchHysteresis() {
        XCTAssertFalse(GestureClassifier.updatePinch(wasPinching: false, ratio: 0.40))
        XCTAssertTrue(GestureClassifier.updatePinch(wasPinching: false, ratio: 0.31))
        XCTAssertTrue(GestureClassifier.updatePinch(wasPinching: true, ratio: 0.40))
        XCTAssertTrue(GestureClassifier.updatePinch(wasPinching: true, ratio: 0.44))
        XCTAssertFalse(GestureClassifier.updatePinch(wasPinching: true, ratio: 0.46))
    }

    func testIndexThumbNotConfusedWithFourFinger() {
        let exclusive = HandFixtures.openHand(at: Vec2(200, 200), pinching: true)
        XCTAssertTrue(GestureClassifier.isIndexThumbExclusive(joints: exclusive.rawJoints))
        XCTAssertLessThan(GestureClassifier.pinchRatio(joints: exclusive.rawJoints), PinchConstants.pinchOn)

        let four = HandFixtures.openHand(at: Vec2(200, 200), fourFinger: true)
        XCTAssertLessThan(GestureClassifier.fourFingerPairMax(joints: four.rawJoints), PinchConstants.fourFingerOn)
        XCTAssertFalse(GestureClassifier.isIndexThumbExclusive(joints: four.rawJoints))
    }

    func testPinchTrackerEdgesAndFill() {
        var tracker = PinchTracker(engageFramesRequired: 3)
        let pinched = HandFixtures.openHand(at: Vec2(200, 200), pinching: true).rawJoints
        let open = HandFixtures.openHand(at: Vec2(200, 200), pinching: false).rawJoints

        XCTAssertFalse(tracker.update(rawJoints: pinched, dt: 0.05).pinching)
        XCTAssertFalse(tracker.update(rawJoints: pinched, dt: 0.05).pinching)
        let r1 = tracker.update(rawJoints: pinched, dt: 0.05)
        XCTAssertTrue(r1.pinching)
        XCTAssertTrue(r1.started)
        XCTAssertFalse(r1.ended)
        XCTAssertGreaterThanOrEqual(r1.fill, 0.85)

        let r2 = tracker.update(rawJoints: pinched, dt: 0.05)
        XCTAssertTrue(r2.pinching)
        XCTAssertFalse(r2.started)

        let r3 = tracker.update(rawJoints: open, dt: 0.05)
        XCTAssertFalse(r3.pinching)
        XCTAssertTrue(r3.ended)
    }
}
