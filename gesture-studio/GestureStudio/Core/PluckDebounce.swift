import Foundation

/// Per-(fingertip, string) pluck debounce so jitter / repeated frames don't multi-fire.
public struct PluckDebounce {
    public var cooldownMs: Double
    private var lastPluckMs: [String: Double] = [:]

    public init(cooldownMs: Double = 120) {
        self.cooldownMs = cooldownMs
    }

    public mutating func reset() {
        lastPluckMs.removeAll()
    }

    private func key(trackID: Int, tip: TipKind, stringID: Int) -> String {
        "\(trackID):\(tip.rawValue):\(stringID)"
    }

    /// Returns true if this pluck should fire now.
    public mutating func shouldPluck(
        trackID: Int,
        tip: TipKind,
        stringID: Int,
        nowMs: Double
    ) -> Bool {
        let k = key(trackID: trackID, tip: tip, stringID: stringID)
        if let last = lastPluckMs[k], nowMs - last < cooldownMs {
            return false
        }
        lastPluckMs[k] = nowMs
        return true
    }
}
