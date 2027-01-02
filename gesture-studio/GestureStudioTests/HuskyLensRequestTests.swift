import Foundation
import Network
import XCTest
@testable import GestureStudio

final class HuskyLensRequestTests: XCTestCase {
    func testRequestAsksForHandResults() throws {
        let data = HuskyLensHandSource.requestPayload(algorithm: 8, id: 42)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["cmd"] as? String, "get_result")
        XCTAssertEqual(obj["algorithm"] as? Int, 8)
        XCTAssertEqual(obj["correlation_id"] as? String, "gesture-studio-42")
    }

    func testAnswersAreSortedOut() {
        XCTAssertEqual(HuskyLensHandSource.classifyAnswer(#"{"ret":"success","correlation_id":"gesture-studio-1","results":[{"id":1}]}"#), .hands)
        XCTAssertEqual(HuskyLensHandSource.classifyAnswer(#"{"ret":"success","correlation_id":"gesture-studio-2","results":[]}"#), .noHands)
        XCTAssertEqual(HuskyLensHandSource.classifyAnswer(#"{"ret":"failed","msg":"algorithm not running","correlation_id":"gesture-studio-3"}"#),
                       .refused("algorithm not running"))
        XCTAssertNil(HuskyLensHandSource.classifyAnswer(#"{"ret":"success","correlation_id":"arduino-mqtt-9","results":[]}"#),
                     "someone else's answer")
        XCTAssertNil(HuskyLensHandSource.classifyAnswer("not json"))
    }

    func testMacTrackingPreferredAndCameraTakesOverWhenItLosesTheHand() {
        // Both see the hand: Mac tracking.
        XCTAssertFalse(HandSourceChoice.useHusky(now: 10, visionHandsAt: 9.95, huskyHandsAt: 9.95, currentlyHusky: false))
        // Mac lost it, camera still has it: camera.
        XCTAssertTrue(HandSourceChoice.useHusky(now: 10, visionHandsAt: 9.5, huskyHandsAt: 9.95, currentlyHusky: false))
        // Mac sees it again: back to Mac.
        XCTAssertFalse(HandSourceChoice.useHusky(now: 10, visionHandsAt: 9.98, huskyHandsAt: 9.98, currentlyHusky: true))
        // Nobody sees it: Mac (so gestures end cleanly).
        XCTAssertFalse(HandSourceChoice.useHusky(now: 10, visionHandsAt: 8, huskyHandsAt: 8, currentlyHusky: true))
    }

    /// End to end against a stand-in camera: connect, ask for results, get a hand back.
    func testAsksTheCameraAndGetsAHand() throws {
        let camera = try FakeHuskyLens()
        defer { camera.stop() }
        let port = try camera.waitForPort(timeout: 2)
        let source = HuskyLensHandSource(config: .init(brokerHost: "127.0.0.1", brokerPort: port, pollInterval: 0.02))
        source.viewSize = Vec2(1280, 720)
        source.start()
        defer { source.stop() }
        let deadline = Date().addingTimeInterval(5)
        var frame: HandFrame?
        while Date() < deadline {
            if let f = source.mailbox.peek(), !f.tracks.isEmpty { frame = f; break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertGreaterThan(camera.requestCount, 0, "the app asked the camera for results")
        let hand = try XCTUnwrap(frame?.tracks.first, "a hand came back")
        XCTAssertGreaterThan(hand.hand.joint(.indexTip).y, 0)
        XCTAssertTrue(source.handStatusLine().contains("/s"), source.handStatusLine())
    }
}

/// Answers CONNECT with CONNACK and every `get_result` on usr/cmd with one hand on usr/response.
private final class FakeHuskyLens: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake-huskylens")
    private let lock = NSLock()
    private var requests = 0
    private var portValue: UInt16?
    var requestCount: Int { lock.lock(); defer { lock.unlock() }; return requests }

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] c in self?.serve(c) }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.portValue = self?.listener.port?.rawValue
                ready.signal()
            }
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 2)
    }

    func waitForPort(timeout: TimeInterval) throws -> UInt16 {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let p = portValue { return p }
            Thread.sleep(forTimeInterval: 0.01)
        }
        throw NSError(domain: "FakeHuskyLens", code: 1)
    }

    func stop() { listener.cancel() }

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        var buffer = Data()
        func loop() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, _ in
                guard let self else { return }
                if let data { buffer.append(data) }
                while let (type, _, payload, used) = MQTTPacket.parse(buffer) {
                    buffer.removeFirst(used)
                    self.handle(type: type, payload: payload, on: c)
                }
                if done { c.cancel(); return }
                loop()
            }
        }
        loop()
    }

    private func handle(type: UInt8, payload: Data, on c: NWConnection) {
        switch type {
        case 0x10:
            c.send(content: Data([0x20, 0x02, 0x00, 0x00]), completion: .contentProcessed { _ in })
        case 0x80:
            let id = payload.prefix(2)
            c.send(content: Data([0x90, 0x03]) + id + Data([0x00]), completion: .contentProcessed { _ in })
        case 0x30:
            guard payload.count > 2 else { return }
            let topicLen = Int(payload[payload.startIndex]) << 8 | Int(payload[payload.startIndex + 1])
            let topic = String(decoding: payload.dropFirst(2).prefix(topicLen), as: UTF8.self)
            let body = payload.dropFirst(2 + topicLen)
            guard topic == "usr/cmd",
                  let obj = try? JSONSerialization.jsonObject(with: Data(body)) as? [String: Any],
                  obj["cmd"] as? String == "get_result" else { return }
            lock.lock(); requests += 1; lock.unlock()
            let cid = obj["correlation_id"] as? String ?? ""
            var joints: [String] = []
            for (i, name) in HuskyLensJointName.allCases.enumerated() {
                joints.append("\"\(name.rawValue)\":[\(600 + i * 4),\(300 + i * 6)]")
            }
            let json = "{\"ret\":\"success\",\"correlation_id\":\"\(cid)\",\"max_id\":1,\"results\":[{\"id\":1,\"xCenter\":640,\"yCenter\":360,\"width\":200,\"height\":200,\"name\":\"hand\",\(joints.joined(separator: ","))}]}"
            var out = Data()
            let t = Array("usr/response".utf8)
            out.append(UInt8(t.count >> 8)); out.append(UInt8(t.count & 0xff)); out.append(contentsOf: t)
            out.append(Data(json.utf8))
            var packet = Data([0x30])
            packet.append(MQTTRemainingLength.encode(out.count))
            packet.append(out)
            c.send(content: packet, completion: .contentProcessed { _ in })
        case 0xC0:
            c.send(content: Data([0xD0, 0x00]), completion: .contentProcessed { _ in })
        default:
            break
        }
    }
}
