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

    func testDeleteOneThingAndClearBoard() {
        var session = StudioSession(viewSize: Vec2(1280, 800))
        session.strings.strings = [
            HarpString(id: 1, a: Vec2(100, 300), b: Vec2(400, 300), freq: 261.63, noteName: "C4"),
            HarpString(id: 2, a: Vec2(100, 500), b: Vec2(400, 500), freq: 329.63, noteName: "E4"),
        ]

        XCTAssertEqual(session.perform(.deleteString(1)), [.stringDeleted(id: 1)])
        XCTAssertEqual(session.strings.strings.map(\.id), [2])
        XCTAssertEqual(session.perform(.clearBoard), [.boardCleared])
        XCTAssertTrue(session.strings.strings.isEmpty)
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

    func testButtonsAreClearBoardAndXRay() {
        XCTAssertEqual(BoardLayout.buttons().map(\.action), [.clearBoard, .toggleXRay, .toggleCursor])
    }

}
