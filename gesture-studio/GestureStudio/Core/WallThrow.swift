import Foundation

/// Throwing a window onto a projector, from the keyboard (W / B).
public enum WallGesture: String, Equatable, Sendable {
    case throwToWall
    case bringBack
}

public enum HandShape {
    /// A closed fist: at least three of the four fingertips are curled back nearer
    /// the wrist than their middle knuckles, and tucked in close to the palm.
    public static func isFist(_ hand: ObservedHand) -> Bool {
        let wrist = hand.joint(.wrist)
        let size = hand.handSize
        let fingers: [(JointIndex, JointIndex)] = [(.indexTip, .indexPIP), (.middleTip, .middlePIP), (.ringTip, .ringPIP), (.littleTip, .littlePIP)]
        var curled = 0
        for (tip, pip) in fingers {
            let dt = Geometry.dist(hand.joint(tip), wrist)
            let dp = Geometry.dist(hand.joint(pip), wrist)
            if dt < dp * 0.9 && dt < size * 1.3 { curled += 1 }
        }
        return curled >= 3
    }
}

/// Screen math for moving windows. Cocoa screens use a bottom-left origin; the
/// Accessibility API uses a top-left origin measured from the primary screen.
public enum WallGeometry {
    public struct Rect: Equatable, Sendable {
        public var x, y, w, h: Double
        public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
    }

    /// Cocoa screen rect → Accessibility (top-left) rect.
    public static func accessibilityRect(_ cocoa: Rect, primaryHeight: Double) -> Rect {
        Rect(x: cocoa.x, y: primaryHeight - (cocoa.y + cocoa.h), w: cocoa.w, h: cocoa.h)
    }

    /// The projector: the biggest screen that isn't the main one (index 0 is the
    /// screen with the menu bar). Nil when only one screen is connected.
    public static func wallScreenIndex(_ screens: [Rect]) -> Int? {
        guard screens.count > 1 else { return nil }
        return (1..<screens.count).max { screens[$0].w * screens[$0].h < screens[$1].w * screens[$1].h }
    }

    /// Where a window goes when it comes back and we don't remember where it was.
    public static func homeRect(on visible: Rect) -> Rect {
        let w = visible.w * 0.7, h = visible.h * 0.7
        return Rect(x: visible.x + (visible.w - w) / 2, y: visible.y + (visible.h - h) / 2, w: w, h: h)
    }
}
