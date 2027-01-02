import Foundation

/// Throwing a window onto a projector: make a fist, then swipe it up to send the
/// window to the wall, or swipe it down to bring it back.
public enum WallGesture: String, Equatable, Sendable {
    case throwToWall
    case bringBack
}

public struct FistThrowDetector: Equatable, Sendable {
    /// How far the fist must travel, as a share of the view's height.
    public var swipeFraction = 0.16
    /// ...within this long.
    public var swipeWindowMs = 450.0
    /// Fist must be held this long before a swipe counts (filters hands closing mid-strum).
    public var settleMs = 60.0
    /// Quiet time after a throw, so one swipe never fires twice.
    public var cooldownMs = 900.0

    private struct Track: Equatable, Sendable {
        var fistSinceMs: Double
        var samples: [Sample]
        /// Must open the hand before throwing again.
        var spent: Bool
    }
    private struct Sample: Equatable, Sendable {
        var t: Double
        var p: Vec2
    }
    private var tracks: [Int: Track] = [:]
    private var quietUntilMs = -Double.infinity

    public init() {}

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

    /// Returns any throw this frame, and the hands currently held in a fist (the
    /// strings ignore those).
    public mutating func update(tracks frameTracks: [HandTrack], nowMs: Double, viewSize: Vec2) -> (gestures: [WallGesture], fists: Set<Int>) {
        var fists = Set<Int>()
        var out: [WallGesture] = []
        var next: [Int: Track] = [:]
        for t in frameTracks where t.missingMs < 120 {
            guard Self.isFist(t.hand) else { continue }
            fists.insert(t.id)
            var tr = tracks[t.id] ?? Track(fistSinceMs: nowMs, samples: [], spent: false)
            tr.samples.append(Sample(t: nowMs, p: t.hand.centroid))
            tr.samples.removeAll { nowMs - $0.t > swipeWindowMs }
            if !tr.spent, nowMs - tr.fistSinceMs >= settleMs, nowMs >= quietUntilMs, let first = tr.samples.first {
                let dy = t.hand.centroid.y - first.p.y
                let dx = t.hand.centroid.x - first.p.x
                let need = swipeFraction * max(1, viewSize.y)
                if abs(dy) >= need, abs(dy) > 1.5 * abs(dx) {
                    out.append(dy < 0 ? .throwToWall : .bringBack)
                    tr.spent = true
                    quietUntilMs = nowMs + cooldownMs
                }
            }
            next[t.id] = tr
        }
        tracks = next
        return (out, fists)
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
