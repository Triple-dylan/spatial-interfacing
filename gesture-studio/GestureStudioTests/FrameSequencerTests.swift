import XCTest
@testable import GestureStudio

final class FrameSequencerTests: XCTestCase {
    func testRepeatedFrameProducesExactlyOnePluck() {
        var session = StudioSession()
        session.strings.strings = [
            HarpString(id: 1, a: Vec2(400, 100), b: Vec2(400, 700), freq: 261.63, noteName: "C4")
        ]

        // Open hand whose index crosses the string once.
        var track = TestHands.track(id: 7, at: Vec2(350, 400), prevIndex: Vec2(350, 400))
        var joints = track.hand.rawJoints
        joints[JointIndex.indexTip.rawValue] = Vec2(450, 400)
        track.hand.rawJoints = joints
        track.hand.joints = joints

        let frame = TestHands.frame(sequence: 42, tracks: [track], timestamp: 1.0)

        let first = session.process(frame)
        let plucksFirst = first.filter {
            if case .pluck = $0 { return true }
            return false
        }
        XCTAssertEqual(plucksFirst.count, 1, "first consume must pluck exactly once")

        // Re-feed the identical snapshot (render loop bug in the Python prototype).
        let second = session.process(frame)
        let plucksSecond = second.filter {
            if case .pluck = $0 { return true }
            return false
        }
        XCTAssertEqual(plucksSecond.count, 0, "repeated sequence must not pluck again")
        XCTAssertEqual(second.count, 0)
    }

    func testMailboxConsumesOnce() {
        let mailbox = HandFrameMailbox()
        let frame = TestHands.frame(sequence: 5, tracks: [])
        mailbox.publish(frame)
        XCTAssertNotNil(mailbox.consumeForGestures())
        XCTAssertNil(mailbox.consumeForGestures())
        // Newer sequence can be consumed.
        mailbox.publish(TestHands.frame(sequence: 6, tracks: []))
        XCTAssertNotNil(mailbox.consumeForGestures())
    }
}
