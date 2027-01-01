import XCTest
@testable import GestureStudio

final class GestureEventTests: XCTestCase {
    func testCollectorEmitsExactlyOncePerKey() {
        var collector = GestureEventCollector()
        collector.emit(.pinchStart(trackID: 1))
        collector.emit(.pinchStart(trackID: 1))
        collector.emit(.pinchStart(trackID: 2))
        collector.emit(.pluck(stringID: 9, freq: 440, trackID: 1, tip: .index))
        collector.emit(.pluck(stringID: 9, freq: 440, trackID: 1, tip: .index))
        collector.emit(.pluck(stringID: 9, freq: 440, trackID: 1, tip: .middle))
        XCTAssertEqual(collector.events.count, 4)
    }

    func testTwoHandsDoNotDoubleFirePinchStart() {
        var world = StringWorld()
        let a = TestHands.track(id: 1, at: Vec2(200, 400), pinching: true, pinchStarted: true)
        let b = TestHands.track(id: 2, at: Vec2(700, 400), pinching: true, pinchStarted: true)
        let events = world.update(tracks: [a, b], nowMs: 0)
        let starts = events.filter { if case .pinchStart = $0 { return true }; return false }
        XCTAssertEqual(starts.count, 2)
        // Only one draft (first started hand wins create).
        XCTAssertNotNil(world.draft)
        XCTAssertEqual(world.draft?.trackID, 1)
    }
}
