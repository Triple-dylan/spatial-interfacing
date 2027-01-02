import XCTest
@testable import GestureStudio

/// The layers that make Control mode land where you mean.
final class PreciseCursorTests: XCTestCase {
    let view = Vec2(1280, 800)

    /// Open hand at `p` with the thumb `closed` of the way to the index tip
    /// (0 open, 1 touching), and an optional `thumbOut` for a wide-open thumb.
    private func hand(_ p: Vec2, closed: Double = 0, thumbOut: Double = 45, confidence: Double = 1, scale: Double = 1) -> ObservedHand {
        var h = HandFixtures.openHand(at: p, scale: scale)
        var j = h.joints
        j[4] = j[8] + Vec2(-thumbOut * scale * (1 - closed), 0)
        h = ObservedHand(joints: j, rawJoints: j, chirality: .right, confidence: confidence)
        return h
    }

    private func track(_ h: ObservedHand, pinching: Bool = false, missingMs: Double = 0) -> HandTrack {
        var t = HandTrack(id: 1, hand: h)
        t.pinching = pinching
        t.missingMs = missingMs
        return t
    }

    private func px(_ c: GestureCursor) -> Vec2 {
        Vec2(c.target!.x * c.screen.x, c.target!.y * c.screen.y)
    }

    func testTheCursorHoldsStillWhileYouPinch() {
        var c = GestureCursor()
        var t = 0.0
        let p = Vec2(600, 400)
        for _ in 0..<15 { _ = c.update(tracks: [track(hand(p))], nowMs: t, viewSize: view); t += 33 }
        let before = px(c)
        // Thumb closes over 6 frames while the whole hand drifts 25 points (it always does).
        for i in 1...6 {
            let f = Double(i) / 6 * 0.92
            _ = c.update(tracks: [track(hand(p + Vec2(Double(i) * 4, Double(i) * 2), closed: f))], nowMs: t, viewSize: view)
            t += 33
            XCTAssertTrue(c.clickLocked, "locked from the first closing frame (\(i))")
        }
        for _ in 0..<3 {
            _ = c.update(tracks: [track(hand(p + Vec2(25, 12), closed: 0.95), pinching: true)], nowMs: t, viewSize: view)
            t += 33
        }
        let clicks = c.update(tracks: [track(hand(p + Vec2(25, 12), thumbOut: 62))], nowMs: t, viewSize: view)
        XCTAssertEqual(clicks, [.click])
        XCTAssertLessThan(Geometry.dist(px(c), before), 2, "the click lands where you pointed, not where the pinch pulled")
    }

    func testSlowMovesArePreciseAndFastMovesReachFar() {
        // Slow: 1.5 points a frame for a second.
        var slow = GestureCursor()
        var t = 0.0
        for i in 0..<45 { _ = slow.update(tracks: [track(hand(Vec2(500 + Double(i) * 1.5, 400)))], nowMs: t, viewSize: view); t += 33 }
        let slowMoved = px(slow).x - slow.normalized(GestureCursor.anchor(hand(Vec2(500, 400))), viewSize: view).x * slow.screen.x
        let absoluteMoved = (slow.normalized(GestureCursor.anchor(hand(Vec2(566, 400))), viewSize: view).x
            - slow.normalized(GestureCursor.anchor(hand(Vec2(500, 400))), viewSize: view).x) * slow.screen.x
        XCTAssertLessThan(slowMoved, absoluteMoved * 0.75, "slow moves move the cursor less (finer control)")
        XCTAssertGreaterThan(slowMoved, absoluteMoved * 0.3)

        // Fast: 30 points a frame, then stop; the cursor ends on where the hand points.
        var fast = GestureCursor()
        t = 0
        for i in 0..<20 { _ = fast.update(tracks: [track(hand(Vec2(300 + Double(i) * 30, 400)))], nowMs: t, viewSize: view); t += 33 }
        for _ in 0..<20 { _ = fast.update(tracks: [track(hand(Vec2(870, 400)))], nowMs: t, viewSize: view); t += 33 }
        let aim = fast.normalized(GestureCursor.anchor(hand(Vec2(870, 400))), viewSize: view).x * fast.screen.x
        XCTAssertEqual(px(fast).x, aim, accuracy: fast.screen.x * 0.04, "big fast moves still cross the screen")
    }

    func testARestingHandDoesNotJitter() {
        var c = GestureCursor()
        var t = 0.0
        var rng = SystemRandomNumberGenerator()
        var seen: [Vec2] = []
        for i in 0..<90 {
            let jitter = Vec2(Double.random(in: -1.5...1.5, using: &rng), Double.random(in: -1.5...1.5, using: &rng))
            _ = c.update(tracks: [track(hand(Vec2(640, 400) + jitter))], nowMs: t, viewSize: view)
            t += 33
            if i >= 20 { seen.append(px(c)) }
        }
        let xs = seen.map(\.x), ys = seen.map(\.y)
        XCTAssertLessThan(xs.max()! - xs.min()!, 2.5, "a resting hand keeps the cursor still")
        XCTAssertLessThan(ys.max()! - ys.min()!, 2.5)
        XCTAssertTrue(c.still)
    }

    func testBadFramesHoldTheCursorInsteadOfJumping() {
        var c = GestureCursor()
        var t = 0.0
        for _ in 0..<10 { _ = c.update(tracks: [track(hand(Vec2(600, 400)))], nowMs: t, viewSize: view); t += 33 }
        let before = px(c)
        _ = c.update(tracks: [track(hand(Vec2(900, 200), confidence: 0.2))], nowMs: t, viewSize: view); t += 33
        XCTAssertEqual(px(c), before, "an unsure hand is ignored")
        _ = c.update(tracks: [track(hand(Vec2(900, 200)), missingMs: 40)], nowMs: t, viewSize: view); t += 33
        XCTAssertEqual(px(c), before, "a guessed (coasting) hand is ignored")
        _ = c.update(tracks: [track(hand(Vec2(610, 400), scale: 1.8))], nowMs: t, viewSize: view); t += 33
        XCTAssertEqual(px(c), before, "a misread (hand size jumps) is ignored")
        XCTAssertEqual(c.skippedFrames, 3)
    }

    func testFastMovesDoNotTrailBehind() {
        var c = GestureCursor()
        var t = 0.0
        var x = 200.0
        for _ in 0..<25 {
            _ = c.update(tracks: [track(hand(Vec2(x, 400)))], nowMs: t, viewSize: view)
            t += 33
            x += 28
        }
        let aim = c.normalized(GestureCursor.anchor(hand(Vec2(x - 28, 400))), viewSize: view).x * c.screen.x
        XCTAssertGreaterThan(px(c).x, aim - c.screen.x * 0.05, "at most a small lag on a fast sweep")
        XCTAssertGreaterThan(c.velocity.x, 0, "velocity is published so the cursor glides between camera frames")
    }

    func testCalibrationMapsYourCornersToTheScreenCorners() throws {
        let corners = [Vec2(0.22, 0.18), Vec2(0.8, 0.2), Vec2(0.78, 0.85), Vec2(0.2, 0.82)]
        let cal = try XCTUnwrap(CursorCalibration(corners: corners))
        let want = CursorCalibration.targets()
        for (p, w) in zip(corners, want) {
            let m = cal.map(p)
            XCTAssertEqual(m.x, w.x, accuracy: 1e-3)
            XCTAssertEqual(m.y, w.y, accuracy: 1e-3)
        }
        let mid = cal.map(Vec2(0.5, 0.5125))
        XCTAssertEqual(mid.x, 0.5, accuracy: 0.03)
        XCTAssertEqual(mid.y, 0.5, accuracy: 0.03)
        XCTAssertNil(CursorCalibration(corners: [Vec2(0.5, 0.5), Vec2(0.5, 0.5), Vec2(0.5, 0.5), Vec2(0.5, 0.5)]), "four points on top of each other are refused")
        let data = try JSONEncoder().encode(cal)
        XCTAssertEqual(try JSONDecoder().decode(CursorCalibration.self, from: data), cal)
    }

    func testCalibratingByHoldingStillOnFourTargets() throws {
        var session = StudioSession(viewSize: view)
        _ = session.perform(.toggleCursor)
        session.calibrating = CalibrationRun()
        let spots = [Vec2(330, 230), Vec2(950, 240), Vec2(940, 620), Vec2(340, 610)]
        var events: [GestureEvent] = []
        var t = 0.0
        var seq: UInt64 = 0
        // A hand that never moves only fills the first target.
        for _ in 0..<80 {
            seq += 1
            events += session.processFresh(TestHands.frame(sequence: seq, tracks: [track(hand(spots[0]))], timestamp: t / 1000))
            t += 33
        }
        XCTAssertEqual(session.calibrating?.step, 1)
        for spot in spots.dropFirst() {
            for i in 0..<40 {
                seq += 1
                let wobble = Vec2(Double(i % 3) - 1, 0)
                events += session.processFresh(TestHands.frame(sequence: seq, tracks: [track(hand(spot + wobble))], timestamp: t / 1000))
                t += 33
            }
        }
        XCTAssertNil(session.calibrating, "done after four targets")
        XCTAssertTrue(events.contains { if case .calibrated = $0 { return true } else { return false } })
        let cal = try XCTUnwrap(session.cursor.calibration)
        // Pointing at a target now puts the cursor on it.
        let first = session.cursor.normalized(GestureCursor.anchor(hand(spots[0])), viewSize: view)
        XCTAssertEqual(first.x, CursorCalibration.targets()[0].x, accuracy: 0.01)
        XCTAssertEqual(first.y, CursorCalibration.targets()[0].y, accuracy: 0.01)
        XCTAssertEqual(cal.corners.count, 4)
        XCTAssertFalse(events.contains { if case .mouse = $0 { return true } else { return false } }, "no clicks while calibrating")
    }
}

/// Reading ffmpeg's pipes must never throw the Objective-C exception that ends the app.
final class PipeReadTests: XCTestCase {
    func testAnEmptyNonBlockingPipeIsTryAgainNotACrash() throws {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&fds), 0)
        defer { close(fds[0]) }
        _ = fcntl(fds[0], F_SETFL, fcntl(fds[0], F_GETFL) | O_NONBLOCK)
        XCTAssertEqual(FFmpegRTSPVideoSource.readChunk(fd: fds[0], maxLength: 64), .timeout)
        let bytes: [UInt8] = [1, 2, 3]
        _ = bytes.withUnsafeBytes { write(fds[1], $0.baseAddress, 3) }
        XCTAssertEqual(FFmpegRTSPVideoSource.readChunk(fd: fds[0], maxLength: 64), .data(Data([1, 2, 3])))
        close(fds[1])
        XCTAssertEqual(FFmpegRTSPVideoSource.readChunk(fd: fds[0], maxLength: 64), .eof)
        let handle = FileHandle(fileDescriptor: fds[0], closeOnDealloc: false)
        XCTAssertEqual(FFmpegRTSPVideoSource.readWithTimeout(handle: handle, maxLength: 64, timeoutMs: 50), .eof)
    }
}
