import Foundation

/// Pinch thresholds (thumb–index distance / hand size).
public enum PinchConstants {
    public static let pinchOn = 0.32
    public static let pinchOff = 0.45
    /// Middle/ring tip must be at least this × hand size from thumb to count as index+thumb only.
    public static let otherFingerClear = 0.38
    /// Four-finger: every pairwise tip distance under this × hand size.
    public static let fourFingerOn = 0.42
    public static let fourFingerOff = 0.55
}

public struct PinchState: Equatable, Sendable {
    public var isPinching: Bool
    public var fill: Double

    public init(isPinching: Bool = false, fill: Double = 0) {
        self.isPinching = isPinching
        self.fill = fill
    }
}

public enum GestureClassifier {
    public static func pinchRatio(joints: [Vec2]) -> Double {
        precondition(joints.count == 21)
        let scale = max(1.0, Geometry.dist(joints[0], joints[9]))
        return Geometry.dist(joints[4], joints[8]) / scale
    }

    public static func updatePinch(
        wasPinching: Bool,
        ratio: Double,
        on: Double = PinchConstants.pinchOn,
        off: Double = PinchConstants.pinchOff
    ) -> Bool {
        if wasPinching {
            return ratio < off
        }
        return ratio < on
    }

    public static func pinchFill(
        ratio: Double,
        on: Double = PinchConstants.pinchOn,
        off: Double = PinchConstants.pinchOff
    ) -> Double {
        if ratio <= on { return 1 }
        if ratio >= off { return 0 }
        return 1.0 - (ratio - on) / (off - on)
    }

    /// Index+thumb pinch is valid only when middle and ring tips are clearly away from the thumb.
    public static func isIndexThumbExclusive(joints: [Vec2]) -> Bool {
        precondition(joints.count == 21)
        let size = max(1.0, Geometry.dist(joints[0], joints[9]))
        let thumb = joints[4]
        let middleClear = Geometry.dist(thumb, joints[12]) / size >= PinchConstants.otherFingerClear
        let ringClear = Geometry.dist(thumb, joints[16]) / size >= PinchConstants.otherFingerClear
        return middleClear && ringClear
    }

    public static func fourFingerPairMax(joints: [Vec2]) -> Double {
        precondition(joints.count == 21)
        let tips = [joints[4], joints[8], joints[12], joints[16]]
        let size = max(1.0, Geometry.dist(joints[0], joints[9]))
        var maxR = 0.0
        for i in 0..<tips.count {
            for j in (i + 1)..<tips.count {
                maxR = max(maxR, Geometry.dist(tips[i], tips[j]) / size)
            }
        }
        return maxR
    }

    public static func updateFourFinger(wasActive: Bool, pairMax: Double) -> Bool {
        if wasActive {
            return pairMax < PinchConstants.fourFingerOff
        }
        return pairMax < PinchConstants.fourFingerOn
    }

    /// Bounding box of the four tips (thumb/index/middle/ring), view space.
    public static func fourTipBounds(joints: [Vec2]) -> CGRectLike {
        let tips = [joints[4], joints[8], joints[12], joints[16]]
        let xs = tips.map(\.x)
        let ys = tips.map(\.y)
        return Geometry.normalizeRect(
            x0: xs.min()!, y0: ys.min()!, x1: xs.max()!, y1: ys.max()!, minSize: 1
        )
    }

    public static func fourTipCentroid(joints: [Vec2]) -> Vec2 {
        let tips = [joints[4], joints[8], joints[12], joints[16]]
        let sum = tips.reduce(Vec2.zero, +)
        return sum * 0.25
    }

    /// Spread metric: diagonal of four-tip bbox / hand size.
    public static func fourFingerSpread(joints: [Vec2]) -> Double {
        let b = fourTipBounds(joints: joints)
        let size = max(1.0, Geometry.dist(joints[0], joints[9]))
        return hypot(b.w, b.h) / size
    }
}

/// Per-track pinch with on/off hysteresis and N-frame engage (default 3).
/// Grafted from air-strings / gesture-lab: ratio = tip dist / (wrist→middle MCP).
public struct PinchTracker: Equatable, Sendable {
    public var pinching = false
    public var fill = 0.0
    public var fourFinger = false
    /// Consecutive frames that must satisfy the on-threshold before engage.
    public var engageFramesRequired: Int
    /// Consecutive frames past the off-threshold before a pinch lets go, so
    /// one noisy frame doesn't drop what you're holding.
    public var releaseFramesRequired: Int
    public var pinchEngageCount = 0
    public var pinchReleaseCount = 0
    public var fourEngageCount = 0

    public init(engageFramesRequired: Int = 3, releaseFramesRequired: Int = 3) {
        self.engageFramesRequired = max(1, engageFramesRequired)
        self.releaseFramesRequired = max(1, releaseFramesRequired)
    }

    public mutating func update(rawJoints: [Vec2], dt: Double) -> (
        pinching: Bool, started: Bool, ended: Bool, fill: Double,
        fourFinger: Bool, fourStarted: Bool, fourEnded: Bool, spread: Double
    ) {
        let fourMax = GestureClassifier.fourFingerPairMax(joints: rawJoints)
        let fourRawOn = fourMax < PinchConstants.fourFingerOn
        let fourRawOff = fourMax < PinchConstants.fourFingerOff
        var newFour = fourFinger
        if fourFinger {
            if !fourRawOff {
                newFour = false
                fourEngageCount = 0
            }
        } else if fourRawOn {
            fourEngageCount += 1
            if fourEngageCount >= engageFramesRequired {
                newFour = true
            }
        } else {
            fourEngageCount = 0
        }
        let fourStarted = newFour && !fourFinger
        let fourEnded = !newFour && fourFinger
        fourFinger = newFour
        let spread = GestureClassifier.fourFingerSpread(joints: rawJoints)

        // Index+thumb only when not in four-finger cluster and other fingers clear.
        let ratio = GestureClassifier.pinchRatio(joints: rawJoints)
        let exclusive = GestureClassifier.isIndexThumbExclusive(joints: rawJoints)
        let rawOn = ratio < PinchConstants.pinchOn
        let rawHold = ratio < PinchConstants.pinchOff

        var candidate = pinching
        if pinching {
            if newFour {
                candidate = false
                pinchEngageCount = 0
                pinchReleaseCount = 0
            } else if !rawHold {
                pinchReleaseCount += 1
                if pinchReleaseCount >= releaseFramesRequired {
                    candidate = false
                    pinchEngageCount = 0
                    pinchReleaseCount = 0
                }
            } else {
                pinchReleaseCount = 0
            }
        } else if newFour {
            pinchEngageCount = 0
            candidate = false
        } else if rawOn && exclusive {
            pinchEngageCount += 1
            if pinchEngageCount >= engageFramesRequired {
                candidate = true
            }
        } else {
            pinchEngageCount = 0
            candidate = false
        }

        let started = candidate && !pinching
        let ended = !candidate && pinching
        pinching = candidate

        let target = GestureClassifier.pinchFill(ratio: ratio)
        let alpha = 1.0 - exp(-max(dt, 1e-3) / 0.10)
        fill += (target - fill) * alpha
        if started { fill = max(fill, 0.85) }

        return (pinching, started, ended, fill, fourFinger, fourStarted, fourEnded, spread)
    }
}
