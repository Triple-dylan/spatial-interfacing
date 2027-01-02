import XCTest
@testable import GestureStudio

final class BoardControlsTests: XCTestCase {
    func testHoldingAFingertipPressesOnceUntilItLeaves() {
        var dwell = DwellPress(holdMs: 600)
        let clear = BoardLayout.buttons().first { $0.action == .clearBoard }!
        let tip = clear.rect.center

        XCTAssertTrue(dwell.update(targets: [clear], fingertips: [tip], dtMs: 300).isEmpty)
        XCTAssertEqual(dwell.progress[clear.id] ?? 0, 0.5, accuracy: 0.01)
        XCTAssertEqual(dwell.update(targets: [clear], fingertips: [tip], dtMs: 350).map(\.id), [clear.id])
        XCTAssertTrue(dwell.update(targets: [clear], fingertips: [tip], dtMs: 1000).isEmpty, "no repeat while held")

        _ = dwell.update(targets: [clear], fingertips: [Vec2(900, 700)], dtMs: 16)
        XCTAssertNil(dwell.progress[clear.id])
        XCTAssertTrue(dwell.update(targets: [clear], fingertips: [tip], dtMs: 300).isEmpty)
        XCTAssertFalse(dwell.update(targets: [clear], fingertips: [tip], dtMs: 300).isEmpty, "can press again")
    }

    func testXRayToolDrawsBoxWithOnePinchAndNoString() {
        var session = StudioSession(viewSize: Vec2(1280, 800))
        session.selectTool(.xray)
        let f1 = TestHands.frame(sequence: 1, tracks: [
            TestHands.track(id: 1, at: Vec2(200, 200), pinching: true, pinchStarted: true),
        ], timestamp: 0)
        let f2 = TestHands.frame(sequence: 2, tracks: [
            TestHands.track(id: 1, at: Vec2(500, 450), pinching: true),
        ], timestamp: 0.033)
        let f3 = TestHands.frame(sequence: 3, tracks: [
            TestHands.track(id: 1, at: Vec2(500, 450), pinchEnded: true),
        ], timestamp: 0.066)
        _ = session.processFresh(f1)
        XCTAssertNotNil(session.windows.draft)
        _ = session.processFresh(f2)
        XCTAssertEqual(session.windows.draft?.rect.w ?? 0, 300, accuracy: 2)
        let events = session.processFresh(f3)
        XCTAssertEqual(session.windows.windows.count, 1)
        XCTAssertTrue(session.strings.strings.isEmpty, "X-ray tool must not make strings")
        XCTAssertNil(session.strings.draft)
        XCTAssertTrue(events.contains { if case .windowLocked = $0 { return true }; return false })
        let rect = session.windows.windows[0].rect
        XCTAssertEqual(rect.x, 200, accuracy: 2)
        XCTAssertEqual(rect.h, 250, accuracy: 2)
    }

    func testTinyXRayDragIsDropped() {
        var session = StudioSession(viewSize: Vec2(1280, 800))
        session.selectTool(.xray)
        _ = session.processFresh(TestHands.frame(sequence: 1, tracks: [
            TestHands.track(id: 1, at: Vec2(200, 200), pinching: true, pinchStarted: true),
        ], timestamp: 0))
        _ = session.processFresh(TestHands.frame(sequence: 2, tracks: [
            TestHands.track(id: 1, at: Vec2(220, 215), pinchEnded: true),
        ], timestamp: 0.033))
        XCTAssertTrue(session.windows.windows.isEmpty)
        XCTAssertNil(session.windows.draft)
    }

    func testDeleteOneThingAndClearBoard() {
        var session = StudioSession(viewSize: Vec2(1280, 800))
        session.strings.strings = [
            HarpString(id: 1, a: Vec2(100, 300), b: Vec2(400, 300), freq: 261.63, noteName: "C4"),
            HarpString(id: 2, a: Vec2(100, 500), b: Vec2(400, 500), freq: 329.63, noteName: "E4"),
        ]
        session.windows.windows = [XRayWindowModel(id: 7, rect: CGRectLike(x: 600, y: 200, w: 300, h: 200))]

        XCTAssertEqual(session.perform(.deleteString(1)), [.stringDeleted(id: 1)])
        XCTAssertEqual(session.strings.strings.map(\.id), [2])
        XCTAssertEqual(session.perform(.deleteWindow(7)), [.windowDeleted(id: 7)])
        XCTAssertTrue(session.windows.windows.isEmpty)

        session.windows.windows = [XRayWindowModel(id: 8, rect: CGRectLike(x: 600, y: 200, w: 300, h: 200))]
        XCTAssertEqual(session.perform(.clearBoard), [.boardCleared])
        XCTAssertTrue(session.strings.strings.isEmpty)
        XCTAssertTrue(session.windows.windows.isEmpty)
    }

    func testFingertipHoldOnDeleteHandleRemovesString() {
        var session = StudioSession(viewSize: Vec2(1280, 800))
        let s = HarpString(id: 3, a: Vec2(300, 400), b: Vec2(700, 400), freq: 261.63, noteName: "C4")
        session.strings.strings = [s]
        let handle = BoardLayout.deleteHandle(for: s)
        var t = 0.0
        var seq: UInt64 = 0
        for _ in 0..<30 {
            seq += 1
            t += 0.033
            _ = session.processFresh(TestHands.frame(sequence: seq, tracks: [
                TestHands.track(id: 4, at: handle.center),
            ], timestamp: t))
            if session.strings.strings.isEmpty { break }
        }
        XCTAssertTrue(session.strings.strings.isEmpty, "holding a fingertip on ✕ deletes the string")
    }

    func testWindowDeleteHandleSitsClearOfTheResizeCorner() {
        let w = XRayWindowModel(id: 1, rect: CGRectLike(x: 300, y: 200, w: 240, h: 180))
        let handle = BoardLayout.deleteHandle(for: w)
        XCTAssertLessThan(handle.maxY, w.rect.minY, "above the box, so pinching the corner resizes")
        let top = XRayWindowModel(id: 2, rect: CGRectLike(x: 300, y: 10, w: 240, h: 180))
        XCTAssertGreaterThanOrEqual(BoardLayout.deleteHandle(for: top).minY, 4, "stays on screen")
    }

    func testPinchNearACornerGrabsItForResize() {
        var world = WindowWorld()
        world.windows = [XRayWindowModel(id: 1, rect: CGRectLike(x: 300, y: 200, w: 240, h: 180))]
        // 25 px off the bottom-right corner: tracking is rarely pixel-exact.
        let near = Vec2(540 + 18, 380 + 18)
        _ = world.update(tracks: [TestHands.track(id: 1, at: near, pinching: true, pinchStarted: true)], nowMs: 0)
        XCTAssertEqual(world.edit?.mode, .resize)
    }

    func testOnlyClearBoardButtonIsLeft() {
        XCTAssertEqual(BoardLayout.buttons().map(\.action), [.clearBoard])
    }

    func testBothHandsPinchingPullOutABoxAndNoString() {
        var session = StudioSession(viewSize: Vec2(1280, 800))
        // First hand pinches (a string starts), second hand joins a moment later.
        _ = session.processFresh(TestHands.frame(sequence: 1, tracks: [
            TestHands.track(id: 1, at: Vec2(300, 250), pinching: true, pinchStarted: true),
        ], timestamp: 0))
        XCTAssertNotNil(session.strings.draft)
        _ = session.processFresh(TestHands.frame(sequence: 2, tracks: [
            TestHands.track(id: 1, at: Vec2(300, 250), pinching: true),
            TestHands.track(id: 2, at: Vec2(600, 500), pinching: true, pinchStarted: true),
        ], timestamp: 0.2))
        XCTAssertNotNil(session.windows.draft, "two pinches start a box")
        XCTAssertNil(session.strings.draft, "the string that had started is dropped")
        _ = session.processFresh(TestHands.frame(sequence: 3, tracks: [
            TestHands.track(id: 1, at: Vec2(250, 200), pinching: true),
            TestHands.track(id: 2, at: Vec2(700, 560), pinching: true),
        ], timestamp: 0.25))
        XCTAssertEqual(session.windows.draft?.rect.w ?? 0, 450, accuracy: 2)
        _ = session.processFresh(TestHands.frame(sequence: 4, tracks: [
            TestHands.track(id: 1, at: Vec2(250, 200), pinchEnded: true),
            TestHands.track(id: 2, at: Vec2(700, 560), pinching: true),
        ], timestamp: 0.3))
        XCTAssertEqual(session.windows.windows.count, 1)
        XCTAssertTrue(session.strings.strings.isEmpty)
        let r = session.windows.windows[0].rect
        XCTAssertEqual(r.x, 250, accuracy: 2)
        XCTAssertEqual(r.h, 360, accuracy: 2)
    }

    func testOneHandStillMakesAString() {
        var session = StudioSession(viewSize: Vec2(1280, 800))
        _ = session.processFresh(TestHands.frame(sequence: 1, tracks: [
            TestHands.track(id: 1, at: Vec2(300, 300), pinching: true, pinchStarted: true),
        ], timestamp: 0))
        _ = session.processFresh(TestHands.frame(sequence: 2, tracks: [
            TestHands.track(id: 1, at: Vec2(700, 320), pinching: true),
        ], timestamp: 0.5))
        _ = session.processFresh(TestHands.frame(sequence: 3, tracks: [
            TestHands.track(id: 1, at: Vec2(700, 320), pinchEnded: true),
        ], timestamp: 0.55))
        XCTAssertNil(session.windows.draft)
        XCTAssertTrue(session.windows.windows.isEmpty)
    }
}
