import XCTest
@testable import GestureStudio

final class MQTTPacketTests: XCTestCase {
    /// CONNACK followed by a PUBLISH, parsed the way MQTTClient311.drainBuffer does:
    /// parse the front packet, then removeFirst(consumed) and parse the next one.
    func testParsesConsecutivePacketsAfterRemovingConsumedBytes() {
        let connack = Data([0x20, 0x02, 0x00, 0x00])
        let topic = Array("usr/result/8".utf8)
        let body = Array(#"{"algorithm":8,"max_id":0,"results":[]}"#.utf8)
        var publish = Data([0x30])
        let remaining = 2 + topic.count + body.count
        publish.append(UInt8(remaining))
        publish.append(UInt8(topic.count >> 8))
        publish.append(UInt8(topic.count & 0xff))
        publish.append(contentsOf: topic)
        publish.append(contentsOf: body)

        var buffer = connack + publish
        guard let first = MQTTPacket.parse(buffer) else { return XCTFail("first packet") }
        XCTAssertEqual(first.type, 0x20)
        XCTAssertEqual(first.consumed, 4)
        buffer.removeFirst(first.consumed)

        guard let second = MQTTPacket.parse(buffer) else { return XCTFail("second packet") }
        XCTAssertEqual(second.type, 0x30)
        XCTAssertEqual(second.consumed, publish.count)
        XCTAssertEqual(second.payload, publish.dropFirst(2))
        buffer.removeFirst(second.consumed)
        XCTAssertTrue(buffer.isEmpty)
    }

    func testIncompletePacketWaitsForMoreBytes() {
        var buffer = Data([0x20, 0x02, 0x00, 0x00, 0x30, 0x05, 0x00])
        buffer.removeFirst(4)
        XCTAssertNil(MQTTPacket.parse(buffer))
    }

    /// Delivers a multi-packet stream on a background queue, draining like the MQTT receive loop.
    func testDrainsPacketStreamOnBackgroundQueue() {
        let connack = Data([0x20, 0x02, 0x00, 0x00])
        var stream = Data()
        for i in 0..<50 {
            let topic = Array("usr/result/8".utf8)
            let body = Array("{\"algorithm\":8,\"max_id\":\(i),\"results\":[]}".utf8)
            var publish = Data([0x30, UInt8(2 + topic.count + body.count)])
            publish.append(contentsOf: [0x00, UInt8(topic.count)])
            publish.append(contentsOf: topic)
            publish.append(contentsOf: body)
            stream.append(publish)
        }
        let done = expectation(description: "background drain")
        let queue = DispatchQueue(label: "test.mqtt.background")
        nonisolated(unsafe) var types: [UInt8] = []
        let all = connack + stream
        queue.async {
            var buffer = Data()
            // Arrive in odd-sized chunks so packets split across reads.
            var cursor = all.startIndex
            while cursor < all.endIndex {
                let end = min(cursor + 7, all.endIndex)
                buffer.append(all[cursor..<end])
                cursor = end
                while let packet = MQTTPacket.parse(buffer) {
                    types.append(packet.type)
                    buffer.removeFirst(packet.consumed)
                }
            }
            XCTAssertTrue(buffer.isEmpty)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(types.count, 51)
        XCTAssertEqual(types.first, 0x20)
        XCTAssertTrue(types.dropFirst().allSatisfy { $0 == 0x30 })
    }
}
