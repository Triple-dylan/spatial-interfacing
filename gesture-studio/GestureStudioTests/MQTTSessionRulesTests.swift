import XCTest
@testable import GestureStudio

final class MQTTSessionRulesTests: XCTestCase {
    func testGenerationGateDropsStaleCallbacks() {
        var gate = MQTTGenerationGate()
        let first = gate.beginAttempt()
        XCTAssertTrue(gate.accepts(first))
        let second = gate.beginAttempt()
        XCTAssertFalse(gate.accepts(first))
        XCTAssertTrue(gate.accepts(second))
    }

    func testFailureCoalescerCountsOneRetryPerOutage() {
        var c = MQTTFailureCoalescer()
        XCTAssertTrue(c.shouldSchedule())
        XCTAssertFalse(c.shouldSchedule(), "failed+cancelled must not double-count")
        c.resetForNewConnectAttempt()
        XCTAssertTrue(c.shouldSchedule())
    }

    func testHealthResetOnlyAfterConnackPlusDwellNotOnTCPReady() {
        XCTAssertFalse(MQTTHealthReset.shouldResetOnTCPReady())
        var health = MQTTHealthReset(healthySeconds: 2)
        XCTAssertFalse(health.shouldResetFailures(at: 10))
        health.noteConnack(at: 10)
        XCTAssertFalse(health.shouldResetFailures(at: 11.5))
        XCTAssertTrue(health.shouldResetFailures(at: 12.0))
    }

    func testMQTTPacketRejectsOversizePayload() {
        // Remaining length claims > 64KB; parser must refuse.
        var data = Data([0x30]) // PUBLISH
        // Encode remaining length 70000
        var rem = 70000
        repeat {
            var encoded = UInt8(rem % 128)
            rem /= 128
            if rem > 0 { encoded |= 0x80 }
            data.append(encoded)
        } while rem > 0
        data.append(contentsOf: [UInt8](repeating: 0, count: 8))
        XCTAssertNil(MQTTPacket.parse(data, maxPayload: MQTTClient311.maxPacketBytes))
    }
}
