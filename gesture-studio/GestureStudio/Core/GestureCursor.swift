import Foundation

/// Drives the Mac's real cursor from your hand: point to move it, quick pinch to
/// click, pinch and hold to press and drag.
public struct GestureCursor: Sendable {
    public enum Mouse: Equatable, Sendable {
        case click
        case down
        case up
    }

    /// Part of the camera picture (each side) you don't need to reach: the middle
    /// of the picture covers the whole screen.
    public var margin = 0.15
    /// Pinch held this long becomes a press-and-drag instead of a click.
    public var holdMs = 380.0

    public private(set) var pointerID: Int?
    /// Where the cursor should be, 0…1 across the screen.
    public private(set) var target: Vec2?
    public private(set) var dragging = false
    private var pinchStartMs: Double?
    private let fx = OneEuroFilter(minCutoff: 1.0, beta: 0.004, dCutoff: 1.0)
    private let fy = OneEuroFilter(minCutoff: 1.0, beta: 0.004, dCutoff: 1.0)

    public init() {}

    public mutating func reset() {
        pointerID = nil
        target = nil
        dragging = false
        pinchStartMs = nil
        fx.reset()
        fy.reset()
    }

    /// The steady part of a pointing hand: between the index knuckle and its middle
    /// joint, so a pinch doesn't yank the cursor.
    public static func anchor(_ hand: ObservedHand) -> Vec2 {
        Geometry.midpoint(hand.joint(.indexMCP), hand.joint(.indexPIP))
    }

    /// Camera-view point → 0…1 screen position.
    public func normalized(_ p: Vec2, viewSize: Vec2) -> Vec2 {
        let span = max(0.05, 1 - 2 * margin)
        return Vec2(
            Geometry.clamp((p.x / max(1, viewSize.x) - margin) / span, 0, 1),
            Geometry.clamp((p.y / max(1, viewSize.y) - margin) / span, 0, 1)
        )
    }

    /// `skip`: hands doing something else (a fist holding a window).
    public mutating func update(tracks: [HandTrack], nowMs: Double, viewSize: Vec2, skip: Set<Int> = []) -> [Mouse] {
        var out: [Mouse] = []
        let live = tracks.filter { $0.missingMs < 150 }
        var pointer = live.first { $0.id == pointerID }
        if pointer == nil || skip.contains(pointer!.id) {
            if dragging { out.append(.up); dragging = false }
            pinchStartMs = nil
            pointer = live.first { !skip.contains($0.id) }
            if let p = pointer {
                pointerID = p.id
                fx.reset(); fy.reset()
            } else {
                pointerID = nil
                return out
            }
        }
        guard let hand = pointer else { return out }
        let n = normalized(Self.anchor(hand.hand), viewSize: viewSize)
        let t = nowMs / 1000
        // Filter in points (not 0…1) so the speed-based smoothing behaves the same at any size.
        target = Vec2(Geometry.clamp(fx.filter(n.x * 1000, t: t) / 1000, 0, 1),
                      Geometry.clamp(fy.filter(n.y * 1000, t: t) / 1000, 0, 1))

        if hand.pinching {
            if pinchStartMs == nil, !dragging { pinchStartMs = nowMs }
            if let s = pinchStartMs, !dragging, nowMs - s >= holdMs {
                out.append(.down)
                dragging = true
                pinchStartMs = nil
            }
        } else {
            if dragging {
                out.append(.up)
                dragging = false
            } else if pinchStartMs != nil {
                out.append(.click)
            }
            pinchStartMs = nil
        }
        return out
    }
}
