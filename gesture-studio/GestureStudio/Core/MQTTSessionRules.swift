import Foundation

/// Coalesce failed+cancelled into a single reconnect step.
public struct MQTTFailureCoalescer: Equatable, Sendable {
    private var scheduled = false

    public init() {}

    public mutating func shouldSchedule() -> Bool {
        if scheduled { return false }
        scheduled = true
        return true
    }

    public mutating func resetForNewConnectAttempt() {
        scheduled = false
    }
}

/// Reconnect failure budget resets only after CONNACK + healthy dwell — never on TCP `.ready`.
public struct MQTTHealthReset: Equatable, Sendable {
    public var sawConnack = false
    public var connackAt: TimeInterval = 0
    public let healthySeconds: TimeInterval

    public init(healthySeconds: TimeInterval = MQTTClient311.healthySecondsBeforeReset) {
        self.healthySeconds = healthySeconds
    }

    public mutating func noteConnack(at now: TimeInterval) {
        sawConnack = true
        connackAt = now
    }

    public func shouldResetFailures(at now: TimeInterval) -> Bool {
        sawConnack && (now - connackAt) >= healthySeconds
    }

    public static func shouldResetOnTCPReady() -> Bool { false }
}

/// Drop callbacks from superseded connections.
public struct MQTTGenerationGate: Equatable, Sendable {
    public private(set) var generation: UInt64 = 0

    public init() {}

    public mutating func beginAttempt() -> UInt64 {
        generation &+= 1
        return generation
    }

    public func accepts(_ callbackGeneration: UInt64) -> Bool {
        callbackGeneration == generation
    }
}
