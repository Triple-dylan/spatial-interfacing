import XCTest
@testable import GestureStudio

final class HuskyLensMQTTParserTests: XCTestCase {
    func testEmptyResults() {
        let msg = HuskyLensMQTTParser.parseOnce(
            #"{"algorithm":8,"max_id":0,"results":[]}"#
        )
        XCTAssertNotNil(msg)
        XCTAssertEqual(msg?.hands.count, 0)
        XCTAssertEqual(msg?.maxID, 0)
    }

    func testNamedKeypoints() {
        var result: [String: Any] = [
            "id": 1,
            "xCenter": 640,
            "yCenter": 360,
            "width": 200,
            "height": 300,
            "name": "hand",
        ]
        for (i, name) in HuskyLensJointName.allCases.enumerated() {
            result[name.rawValue] = [Double(i * 10), Double(100 + i)]
        }
        let root: [String: Any] = [
            "algorithm": 8,
            "max_id": 1,
            "results": [result],
        ]
        let data = try! JSONSerialization.data(withJSONObject: root)
        let json = String(data: data, encoding: .utf8)!
        let msg = HuskyLensMQTTParser.parseOnce(json)!
        XCTAssertEqual(msg.hands.count, 1)
        XCTAssertEqual(msg.hands[0].id, 1)
        XCTAssertEqual(msg.hands[0].joints.count, 21)
        assertNear(msg.hands[0].joints[0].x, 0, tol: 0.01) // wrist
        assertNear(msg.hands[0].joints[8].x, 80, tol: 0.01) // index tip = case index 8
        assertNear(msg.hands[0].joints[8].y, 108, tol: 0.01)
    }

    func testExtendedLittleEndianInt16() {
        // wrist (10,20), then zeros, then force tip slots
        var bytes = [UInt8](repeating: 0, count: 84)
        func write(_ joint: Int, _ x: Int16, _ y: Int16) {
            let o = joint * 4
            let xu = UInt16(bitPattern: x)
            let yu = UInt16(bitPattern: y)
            bytes[o] = UInt8(xu & 0xff)
            bytes[o + 1] = UInt8(xu >> 8)
            bytes[o + 2] = UInt8(yu & 0xff)
            bytes[o + 3] = UInt8(yu >> 8)
        }
        write(0, 100, 200)
        write(4, -5, 50) // thumb tip
        write(8, 120, 80) // index tip
        let root: [String: Any] = [
            "algorithm": 8,
            "max_id": 1,
            "results": [[
                "id": 2,
                "xCenter": 1,
                "yCenter": 2,
                "width": 3,
                "height": 4,
                "name": "",
                "extended": bytes.map { Int($0) },
            ]],
        ]
        let data = try! JSONSerialization.data(withJSONObject: root)
        let json = String(data: data, encoding: .utf8)!
        let msg = HuskyLensMQTTParser.parseOnce(json)!
        XCTAssertEqual(msg.hands[0].id, 2)
        assertNear(msg.hands[0].joints[0].x, 100, tol: 0.01)
        assertNear(msg.hands[0].joints[0].y, 200, tol: 0.01)
        assertNear(msg.hands[0].joints[4].x, -5, tol: 0.01)
        assertNear(msg.hands[0].joints[8].x, 120, tol: 0.01)
    }

    func testExtendedBase64() {
        var bytes = [UInt8](repeating: 0, count: 84)
        bytes[0] = 0xE8; bytes[1] = 0x03 // 1000 LE
        bytes[2] = 0xD0; bytes[3] = 0x07 // 2000 LE
        let b64 = Data(bytes).base64EncodedString()
        let json = """
        {"algorithm":8,"max_id":1,"results":[{"id":3,"xCenter":0,"yCenter":0,"width":0,"height":0,"name":"","extended":"\(b64)"}]}
        """
        let msg = HuskyLensMQTTParser.parseOnce(json)!
        assertNear(msg.hands[0].joints[0].x, 1000, tol: 0.01)
        assertNear(msg.hands[0].joints[0].y, 2000, tol: 0.01)
    }

    func testDropsExactDuplicates() {
        let parser = HuskyLensMQTTParser()
        let payload = #"{"algorithm":8,"max_id":0,"results":[]}"#
        XCTAssertNotNil(parser.parse(payload: payload))
        XCTAssertNil(parser.parse(payload: payload))
        XCTAssertNil(parser.parse(payload: "  \(payload)  "))
        // Different whitespace-normalized? trim makes them equal after first store of trimmed.
        let other = #"{"algorithm":8,"max_id":1,"results":[]}"#
        XCTAssertNotNil(parser.parse(payload: other))
    }

    func testMirrorVideoPoint() {
        let p = Vec2(100, 50)
        let m = MirrorMapping.mirrorVideoPoint(p, width: 1280)
        assertNear(m.x, 1180, tol: 0.01)
        assertNear(m.y, 50, tol: 0.01)
        let roundTrip = MirrorMapping.mirrorVideoPoint(m, width: 1280)
        assertNear(roundTrip.x, 100, tol: 0.01)
    }

    func testMirrorJointsTogetherWithVideo() {
        let joints = [Vec2(10, 10), Vec2(640, 360)]
        let mirrored = MirrorMapping.mirrorJoints(joints, width: 1280)
        assertNear(mirrored[0].x, 1270, tol: 0.01)
        assertNear(mirrored[1].x, 640, tol: 0.01)
    }
}

final class PinchHysteresisNoiseTests: XCTestCase {
    /// Jitter around the on-threshold must not create a string (needs 3 consecutive frames).
    func testNoisyPinchDoesNotEngage() {
        var tracker = PinchTracker(engageFramesRequired: 3)
        let open = HandFixtures.openHand(at: Vec2(300, 300), pinching: false).rawJoints
        var pinched = HandFixtures.openHand(at: Vec2(300, 300), pinching: true).rawJoints
        // Alternate near-threshold noise for many frames.
        for i in 0..<12 {
            let joints = (i % 2 == 0) ? pinched : open
            let r = tracker.update(rawJoints: joints, dt: 1.0 / 30.0)
            XCTAssertFalse(r.pinching, "frame \(i) should not engage under alternating noise")
            XCTAssertFalse(r.started)
        }
    }

    func testThreeConsecutiveFramesEngage() {
        var tracker = PinchTracker(engageFramesRequired: 3)
        let pinched = HandFixtures.openHand(at: Vec2(300, 300), pinching: true).rawJoints
        let open = HandFixtures.openHand(at: Vec2(300, 300), pinching: false).rawJoints

        let r0 = tracker.update(rawJoints: pinched, dt: 0.033)
        XCTAssertFalse(r0.pinching)
        let r1 = tracker.update(rawJoints: pinched, dt: 0.033)
        XCTAssertFalse(r1.pinching)
        let r2 = tracker.update(rawJoints: pinched, dt: 0.033)
        XCTAssertTrue(r2.pinching)
        XCTAssertTrue(r2.started)

        // Letting go takes 3 frames in a row past the release threshold.
        XCTAssertTrue(tracker.update(rawJoints: open, dt: 0.033).pinching)
        XCTAssertTrue(tracker.update(rawJoints: open, dt: 0.033).pinching)
        let r3 = tracker.update(rawJoints: open, dt: 0.033)
        XCTAssertFalse(r3.pinching)
        XCTAssertTrue(r3.ended)
    }

    func testMinLengthDiscardViaSession() {
        var session = StudioSession(viewSize: Vec2(1280, 800))
        // Drive HandTracker with 3-frame engage then a tiny stretch.
        func obs(pinching: Bool, at: Vec2) -> ObservedHand {
            if pinching {
                return HandFixtures.pinchingHand(at: at)
            }
            return HandFixtures.openHand(at: at, pinching: false)
        }
        var seq: UInt64 = 0
        func step(_ hand: ObservedHand) -> [GestureEvent] {
            seq &+= 1
            return session.ingest(observations: [hand], sequence: seq, timestamp: Double(seq) * 0.033, dt: 0.033)
        }
        // Engage pinch (3 frames)
        _ = step(obs(pinching: true, at: Vec2(400, 400)))
        _ = step(obs(pinching: true, at: Vec2(400, 400)))
        _ = step(obs(pinching: true, at: Vec2(400, 400)))
        XCTAssertTrue(session.handTracker.tracks.first?.pinching == true)
        // Tiny stretch below min length
        _ = step(obs(pinching: true, at: Vec2(420, 400)))
        let events = step(obs(pinching: false, at: Vec2(420, 400)))
        // May need another release frame if engage ended mid-way — release open
        _ = events
        // Force release with ended path: open for a couple frames
        _ = step(obs(pinching: false, at: Vec2(420, 400)))
        XCTAssertTrue(session.strings.strings.isEmpty, "short string must be discarded")
    }

    func testFourFingerEngageNeedsConsecutiveFrames() {
        var tracker = PinchTracker(engageFramesRequired: 3)
        let four = HandFixtures.openHand(at: Vec2(200, 200), fourFinger: true).rawJoints
        let open = HandFixtures.openHand(at: Vec2(200, 200), pinching: false).rawJoints
        XCTAssertFalse(tracker.update(rawJoints: four, dt: 0.03).fourFinger)
        XCTAssertFalse(tracker.update(rawJoints: four, dt: 0.03).fourFinger)
        let r = tracker.update(rawJoints: four, dt: 0.03)
        XCTAssertTrue(r.fourFinger)
        XCTAssertTrue(r.fourStarted)
        // Noise break resets
        _ = tracker.update(rawJoints: open, dt: 0.03)
        XCTAssertFalse(tracker.fourFinger)
    }
}

final class JSONLReplayTests: XCTestCase {
    func testReplayIngestsNamedMessages() throws {
        let dir = FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent("gesture-studio-replay-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }

        var hand: [String: Any] = [
            "id": 1, "xCenter": 640, "yCenter": 360, "width": 100, "height": 100, "name": "h",
        ]
        for name in HuskyLensJointName.allCases {
            hand[name.rawValue] = [640.0, 360.0]
        }
        // Tip offsets for a valid open hand
        hand["wrist"] = [640, 500]
        hand["middle_finger_mcp"] = [640, 300]
        hand["thumb_tip"] = [500, 360]
        hand["index_finger_tip"] = [640, 360]
        hand["middle_finger_tip"] = [640, 280]
        hand["ring_finger_tip"] = [700, 300]

        let payloads = (0..<5).map { i -> String in
            let root: [String: Any] = [
                "t": Double(i) * 33.0,
                "payload": ["algorithm": 8, "max_id": 1, "results": [hand]],
            ]
            let data = try! JSONSerialization.data(withJSONObject: root)
            return String(data: data, encoding: .utf8)!
        }
        try payloads.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)

        let source = HuskyLensHandSource()
        source.viewSize = Vec2(1280, 720)
        source.mirrored = false
        let replay = JSONLReplaySource(url: url, handSource: source)
        try replay.load()
        XCTAssertEqual(replay.loadedPayloads().count, 5)

        // Identical inner MQTT bodies collapse after canonical unwrap.
        var frames = 0
        for payload in replay.loadedPayloads() {
            if let frame = source.ingestMQTTJSON(payload) {
                frames += 1
                XCTAssertEqual(frame.tracks.count, 1)
            }
        }
        XCTAssertEqual(frames, 1)

        // Feeding the wrapped JSONL lines also drops duplicates.
        let wrapped = HuskyLensHandSource()
        wrapped.mirrored = false
        var wrappedFrames = 0
        for rawLine in try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline) {
            if wrapped.ingestMQTTJSON(String(rawLine)) != nil {
                wrappedFrames += 1
            }
        }
        XCTAssertEqual(wrappedFrames, 1)

        // Distinct payloads each produce a frame.
        let source2 = HuskyLensHandSource()
        source2.mirrored = false
        for i in 0..<3 {
            var hand2 = hand
            hand2["id"] = i + 1
            hand2["xCenter"] = 640 + i
            let root: [String: Any] = ["algorithm": 8, "max_id": i + 1, "results": [hand2]]
            let data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
            let payload = String(data: data, encoding: .utf8)!
            XCTAssertNotNil(source2.ingestMQTTJSON(payload), "distinct payload \(i)")
        }
    }
}
