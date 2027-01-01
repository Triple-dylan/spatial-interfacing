import XCTest
@testable import GestureStudio

final class ReconnectPolicyTests: XCTestCase {
    func testBackoffIsOneTwoFourThenStopsAfterFive() {
        var policy = ReconnectPolicy(maxFailures: 5)
        XCTAssertEqual(policy.nextDelaySeconds() ?? -1, 1, accuracy: 0.001)
        XCTAssertEqual(policy.nextDelaySeconds() ?? -1, 2, accuracy: 0.001)
        XCTAssertEqual(policy.nextDelaySeconds() ?? -1, 4, accuracy: 0.001)
        XCTAssertEqual(policy.nextDelaySeconds() ?? -1, 8, accuracy: 0.001)
        XCTAssertEqual(policy.nextDelaySeconds() ?? -1, 16, accuracy: 0.001)
        XCTAssertNil(policy.nextDelaySeconds())
        XCTAssertTrue(policy.isExhausted)
    }

    func testResetAllowsRetriesAgain() {
        var policy = ReconnectPolicy(maxFailures: 2)
        XCTAssertEqual(policy.nextDelaySeconds() ?? -1, 1, accuracy: 0.001)
        XCTAssertEqual(policy.nextDelaySeconds() ?? -1, 2, accuracy: 0.001)
        XCTAssertNil(policy.nextDelaySeconds())
        policy.reset()
        XCTAssertFalse(policy.isExhausted)
        XCTAssertEqual(policy.nextDelaySeconds() ?? -1, 1, accuracy: 0.001)
    }
}
