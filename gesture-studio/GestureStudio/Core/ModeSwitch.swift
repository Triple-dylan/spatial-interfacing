import Foundation

/// The two ways your hand works. Studio: your hand plays only inside the camera
/// window (strings, X-ray). Control: your hand drives the Mac's real cursor and
/// throws windows onto the wall, and the camera window shrinks to a corner.
public enum AppMode: String, Sendable, Equatable {
    case studio
    case control

    public var title: String { self == .studio ? "Studio mode" : "Control mode" }
}

/// Hold a peace sign (index and middle fingers up and apart, ring and little
/// fingers folded) still for a second to switch modes. It's deliberate enough
/// that playing or pointing never sets it off.
public struct PeaceSignSwitch: Sendable {
    public var holdMs = 1000.0
    /// How far the hand may wander while holding, as a share of its own size.
    public var steadiness = 0.6
    public var cooldownMs = 1500.0

    private var trackID: Int?
    private var sinceMs = 0.0
    private var anchor = Vec2.zero
    private var spent = false
    private var quietUntil = -Double.infinity
    /// 0…1 while a peace sign is being held (for the on-screen ring).
    public private(set) var progress = 0.0
    public private(set) var progressPoint: Vec2?

    public init() {}

    public static func isPeaceSign(_ hand: ObservedHand) -> Bool {
        let w = hand.joint(.wrist)
        let size = hand.handSize
        func extended(_ tip: JointIndex, _ pip: JointIndex) -> Bool {
            Geometry.dist(hand.joint(tip), w) > Geometry.dist(hand.joint(pip), w) * 1.15
        }
        func folded(_ tip: JointIndex, _ pip: JointIndex) -> Bool {
            Geometry.dist(hand.joint(tip), w) < Geometry.dist(hand.joint(pip), w) * 0.95
        }
        guard extended(.indexTip, .indexPIP), extended(.middleTip, .middlePIP),
              folded(.ringTip, .ringPIP), folded(.littleTip, .littlePIP) else { return false }
        // A V, not two fingers pressed together.
        return Geometry.dist(hand.joint(.indexTip), hand.joint(.middleTip)) > size * 0.3
    }

    /// True on the frame the hold completes.
    public mutating func update(tracks: [HandTrack], nowMs: Double) -> Bool {
        let live = tracks.filter { $0.missingMs < 150 && !$0.pinching }
        let current = live.first { $0.id == trackID && Self.isPeaceSign($0.hand) }
            ?? live.first { Self.isPeaceSign($0.hand) }
        guard let t = current else {
            trackID = nil
            spent = false
            progress = 0
            progressPoint = nil
            return false
        }
        let c = t.hand.centroid
        if t.id != trackID || Geometry.dist(c, anchor) > steadiness * t.hand.handSize {
            trackID = t.id
            sinceMs = nowMs
            anchor = c
        }
        progressPoint = c
        if spent || nowMs < quietUntil {
            progress = 0
            return false
        }
        progress = Geometry.clamp((nowMs - sinceMs) / holdMs, 0, 1)
        if progress >= 1 {
            spent = true
            quietUntil = nowMs + cooldownMs
            progress = 0
            return true
        }
        return false
    }
}
