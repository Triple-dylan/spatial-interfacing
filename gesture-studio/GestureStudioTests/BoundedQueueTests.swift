import XCTest
@testable import GestureStudio

final class BoundedQueueTests: XCTestCase {
    func testDepthOneFrameSlotDropsOldest() {
        let slot = LatestOnlySlot<Int>()
        slot.store(1)
        slot.store(2)
        slot.store(3)
        XCTAssertEqual(slot.take(), 3)
        XCTAssertNil(slot.take())
        XCTAssertEqual(slot.droppedCount, 2)
    }

    func testMQTTInboxCapacityTwoDropsOldest() {
        let inbox = BoundedDroppingQueue<String>(capacity: 2)
        XCTAssertEqual(inbox.push("a"), 0)
        XCTAssertEqual(inbox.push("b"), 0)
        XCTAssertEqual(inbox.push("c"), 1)
        XCTAssertEqual(inbox.pop(), "b")
        XCTAssertEqual(inbox.pop(), "c")
        XCTAssertNil(inbox.pop())
        XCTAssertEqual(inbox.droppedCount, 1)
    }
}
