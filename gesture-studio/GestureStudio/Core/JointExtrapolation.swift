import Foundation

/// Short linear extrapolation for pluck detection when MQTT is a few tens of ms late.
public struct JointExtrapolation: Equatable, Sendable {
    public var maxLeadMs: Double

    public init(maxLeadMs: Double = 50) {
        self.maxLeadMs = maxLeadMs
    }

    /// Extrapolate from `prev` → `curr` by up to `maxLeadMs` past `currTime`.
    public func extrapolate(
        prev: Vec2?,
        curr: Vec2,
        prevTime: TimeInterval?,
        currTime: TimeInterval,
        now: TimeInterval
    ) -> Vec2 {
        guard let prev, let prevTime else { return curr }
        let dt = currTime - prevTime
        guard dt > 1e-4 else { return curr }
        let lead = min(maxLeadMs / 1000.0, max(0, now - currTime))
        guard lead > 0 else { return curr }
        let vx = (curr.x - prev.x) / dt
        let vy = (curr.y - prev.y) / dt
        return Vec2(curr.x + vx * lead, curr.y + vy * lead)
    }
}
