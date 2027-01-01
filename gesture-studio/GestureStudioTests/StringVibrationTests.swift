import XCTest
@testable import GestureStudio

final class StringVibrationTests: XCTestCase {
    func testPluckMovesStringAndEndsStayPinned() {
        var v = StringVibration()
        v.pluck(at: 0.3, offset: 30)
        XCTAssertEqual(v.amplitude, 30, accuracy: 2)
        XCTAssertEqual(v.y.first, 0)
        XCTAssertEqual(v.y.last, 0)
        for _ in 0..<10 { v.step(dt: 1.0 / 60.0, freq: 440) }
        XCTAssertEqual(v.y.first, 0)
        XCTAssertEqual(v.y.last, 0)
        XCTAssertGreaterThan(v.amplitude, 1, "string should still be moving")
    }

    func testVibrationIsStableAndDiesOut() {
        var v = StringVibration()
        v.pluck(at: 0.5, offset: -40)
        var peak = 0.0
        for _ in 0..<(60 * 6) {
            v.step(dt: 1.0 / 60.0, freq: 880)
            peak = max(peak, v.amplitude)
        }
        XCTAssertLessThanOrEqual(peak, 46.5, "explicit steps must not blow up")
        XCTAssertTrue(v.isResting, "string should come to rest after a few seconds")
    }

    func testTouchBendsTowardFinger() {
        var v = StringVibration()
        for _ in 0..<10 { v.push(at: 0.5, offset: 20) }
        let mid = v.y[StringVibration.pointCount / 2]
        XCTAssertGreaterThan(mid, 10)
        XCTAssertLessThanOrEqual(mid, 20.5)
    }

    func testPointsFollowTheString() {
        var v = StringVibration()
        v.pluck(at: 0.5, offset: 10)
        let pts = v.points(from: Vec2(100, 100), to: Vec2(100, 500))
        XCTAssertEqual(pts.count, StringVibration.pointCount)
        XCTAssertEqual(pts.first!, Vec2(100, 100))
        XCTAssertEqual(pts.last!, Vec2(100, 500))
        XCTAssertEqual(abs(pts[StringVibration.pointCount / 2].x - 100), 10, accuracy: 0.5)
    }

    func testColorFollowsPitchAndLength() {
        let low = StringColor.pitchPosition(freq: PitchMapping.midiToFreq(48))
        let high = StringColor.pitchPosition(freq: PitchMapping.midiToFreq(84))
        XCTAssertEqual(low, 0, accuracy: 0.001)
        XCTAssertEqual(high, 1, accuracy: 0.001)
        XCTAssertNotEqual(StringColor.hue(position: 0), StringColor.hue(position: 1))
        let short = StringColor.lengthPosition(lengthPx: 100, viewWidth: 1280, viewHeight: 800)
        let long = StringColor.lengthPosition(lengthPx: 1200, viewWidth: 1280, viewHeight: 800)
        XCTAssertGreaterThan(short, long, "longer strings are lower, so lower on the color scale")
    }
}
