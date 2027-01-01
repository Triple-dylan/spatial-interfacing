import Foundation

/// Exponential reconnect backoff: 1s, 2s, 4s… then stop after `maxFailures`.
/// Never tight-loops; callers must wait for `nextDelay()` before retrying.
public struct ReconnectPolicy: Sendable, Equatable {
    public let maxFailures: Int
    public private(set) var failureCount: Int

    public init(maxFailures: Int = 5) {
        self.maxFailures = max(1, maxFailures)
        self.failureCount = 0
    }

    public var isExhausted: Bool { failureCount >= maxFailures }

    public mutating func reset() {
        failureCount = 0
    }

    /// Records a failure and returns the delay before the next attempt, or `nil` when exhausted.
    public mutating func nextDelaySeconds() -> TimeInterval? {
        guard !isExhausted else { return nil }
        let delay = pow(2.0, Double(failureCount)) // 1, 2, 4, 8, 16
        failureCount += 1
        if failureCount > maxFailures {
            return nil
        }
        return delay
    }
}
