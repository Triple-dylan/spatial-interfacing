import XCTest
@testable import GestureStudio

final class GestureCursorTests: XCTestCase {
    let view = Vec2(1280, 800)

    private func track(_ at: Vec2, pinching: Bool = false, id: Int = 1) -> HandTrack {
        var t = HandTrack(id: id, hand: HandFixtures.openHand(at: at))
        t.pinching = pinching
        return t
    }

    func testMiddleOfThePictureCoversTheWholeScreen() {
        let c = GestureCursor()
        XCTAssertEqual(c.normalized(Vec2(640, 400), viewSize: view), Vec2(0.5, 0.5))
        XCTAssertEqual(c.normalized(Vec2(0.15 * 1280, 0.15 * 800), viewSize: view).x, 0, accuracy: 1e-9)
        XCTAssertEqual(c.normalized(Vec2(1280, 800), viewSize: view), Vec2(1, 1))
    }

    func testQuickPinchClicksAndHeldPinchDrags() {
        var c = GestureCursor()
        XCTAssertEqual(c.update(tracks: [track(Vec2(600, 400))], nowMs: 0, viewSize: view), [])
        XCTAssertNotNil(c.target)
        XCTAssertEqual(c.update(tracks: [track(Vec2(600, 400), pinching: true)], nowMs: 33, viewSize: view), [])
        XCTAssertEqual(c.update(tracks: [track(Vec2(600, 400))], nowMs: 150, viewSize: view), [.click])

        XCTAssertEqual(c.update(tracks: [track(Vec2(600, 400), pinching: true)], nowMs: 200, viewSize: view), [])
        XCTAssertEqual(c.update(tracks: [track(Vec2(620, 400), pinching: true)], nowMs: 620, viewSize: view), [.down])
        XCTAssertTrue(c.dragging)
        XCTAssertEqual(c.update(tracks: [track(Vec2(700, 400), pinching: true)], nowMs: 700, viewSize: view), [])
        XCTAssertEqual(c.update(tracks: [track(Vec2(700, 400))], nowMs: 733, viewSize: view), [.up])
    }

    func testAFistReleasesADragAndNeverClicks() {
        var c = GestureCursor()
        _ = c.update(tracks: [track(Vec2(600, 400), pinching: true)], nowMs: 0, viewSize: view)
        _ = c.update(tracks: [track(Vec2(600, 400), pinching: true)], nowMs: 500, viewSize: view)
        XCTAssertTrue(c.dragging)
        XCTAssertEqual(c.update(tracks: [track(Vec2(600, 400), pinching: true)], nowMs: 533, viewSize: view, skip: [1]), [.up])
        XCTAssertEqual(c.update(tracks: [track(Vec2(600, 400))], nowMs: 566, viewSize: view, skip: [1]), [])
    }

    func testCursorModeTurnsOffTheStrings() {
        var session = StudioSession(viewSize: view)
        XCTAssertEqual(session.perform(.toggleCursor), [.cursorMode(true)])
        var t = 0.0
        for i in 0..<12 {
            var tr = TestHands.track(id: 1, at: Vec2(400 + Double(i) * 20, 400), pinching: true)
            tr.pinchStarted = i == 0
            let events = session.processFresh(TestHands.frame(sequence: UInt64(i + 1), tracks: [tr], timestamp: t))
            XCTAssertFalse(events.contains { if case .stringCreated = $0 { return true } else { return false } })
            t += 0.05
        }
        XCTAssertNil(session.strings.draft)
        XCTAssertTrue(session.cursor.dragging, "a held pinch is a mouse drag now")
        XCTAssertEqual(session.perform(.toggleCursor), [.cursorMode(false)])
    }
}
