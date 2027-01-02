import Foundation

/// The X-ray window: a rectangle on screen that shows your skeleton inside it.
/// Open and close it with the X-ray button (or ✕ on the window). Pinch a corner
/// to resize it, pinch anywhere else inside it to move it.
public struct XRayWindow: Equatable, Sendable {
    public enum Grab: Equatable, Sendable {
        case move(trackID: Int, offset: Vec2)
        case corner(trackID: Int, corner: Geometry.Corner)

        public var trackID: Int {
            switch self {
            case let .move(id, _): return id
            case let .corner(id, _): return id
            }
        }
    }

    public static let minSize = 160.0
    /// How close a pinch must be to a corner to resize instead of move.
    public static let cornerReach = 56.0

    public private(set) var isOpen = false
    public private(set) var rect = CGRectLike(x: 0, y: 0, w: 0, h: 0)
    public private(set) var grab: Grab?

    public init() {}

    /// A window over the middle of the picture, tall enough for head and chest.
    public static func defaultRect(viewSize: Vec2) -> CGRectLike {
        let h = viewSize.y * 0.82
        let w = min(viewSize.x * 0.9, max(minSize, h * 0.72))
        return CGRectLike(x: (viewSize.x - w) / 2, y: viewSize.y * 0.1, w: w, h: h)
    }

    public mutating func open(viewSize: Vec2) {
        isOpen = true
        rect = Self.defaultRect(viewSize: viewSize)
        grab = nil
    }

    public mutating func close() {
        isOpen = false
        grab = nil
    }

    /// Keep the window on screen when the view changes size.
    public mutating func fit(to viewSize: Vec2) {
        guard isOpen else { return }
        var r = rect
        r.w = Geometry.clamp(r.w, Self.minSize, max(Self.minSize, viewSize.x))
        r.h = Geometry.clamp(r.h, Self.minSize, max(Self.minSize, viewSize.y))
        r.x = Geometry.clamp(r.x, 0, max(0, viewSize.x - r.w))
        r.y = Geometry.clamp(r.y, 0, max(0, viewSize.y - r.h))
        rect = r
    }

    /// The ✕ in the window's top-right corner.
    public var closeHandle: CGRectLike {
        let s = BoardLayout.handleSize
        return CGRectLike(x: rect.maxX - s - 10, y: rect.y + 10, w: s, h: s)
    }

    /// Moves or resizes from pinches. Returns the hands it is using, so the
    /// strings ignore those pinches.
    public mutating func update(tracks: [HandTrack], viewSize: Vec2) -> Set<Int> {
        guard isOpen else { return [] }
        if let g = grab {
            if let t = tracks.first(where: { $0.id == g.trackID }), t.pinching, t.missingMs < 250 {
                let p = t.hand.pinchPoint
                switch g {
                case let .move(_, offset):
                    rect.x = Geometry.clamp(p.x - offset.x, -rect.w * 0.5, viewSize.x - rect.w * 0.5)
                    rect.y = Geometry.clamp(p.y - offset.y, -rect.h * 0.5, viewSize.y - rect.h * 0.5)
                case let .corner(_, corner):
                    rect = Geometry.resizeRectFromCorner(rect, corner: corner, point: p, minSize: Self.minSize)
                }
                return [g.trackID]
            }
            grab = nil
        }
        for t in tracks where t.pinchStarted {
            let p = t.hand.pinchPoint
            if Geometry.pointInRect(p, Geometry.expandRect(closeHandle, pad: 8)) { continue }
            if let c = Geometry.hitCorner(p, rect, threshold: Self.cornerReach) {
                grab = .corner(trackID: t.id, corner: c)
                return [t.id]
            }
            if Geometry.pointInRect(p, rect) {
                grab = .move(trackID: t.id, offset: Vec2(p.x - rect.x, p.y - rect.y))
                return [t.id]
            }
        }
        return []
    }
}

/// Smooths face and body points and fades them in and out, so the bones glide
/// and don't pop when a point blinks out for a frame.
public final class LandmarkSmoother: @unchecked Sendable {
    public var fadeIn = 0.15
    public var fadeOut = 0.3
    /// How long a lost point is held before it fades away.
    public var hold = 0.25

    private struct Entry {
        var fx: OneEuroFilter
        var fy: OneEuroFilter
        var value: Vec2
        var lastSeen: Double
        var presence: Double
    }
    private var entries: [String: Entry] = [:]
    private var lastT: Double?

    public init() {}

    public func reset() {
        entries = [:]
        lastT = nil
    }

    public func update(_ raw: [String: Vec2], t: Double) -> (points: [String: Vec2], presence: [String: Double]) {
        let dt = lastT.map { Geometry.clamp(t - $0, 0, 0.2) } ?? 0
        lastT = t
        for (k, v) in raw {
            if var e = entries[k] {
                e.value = Vec2(e.fx.filter(v.x, t: t), e.fy.filter(v.y, t: t))
                e.lastSeen = t
                e.presence = min(1, e.presence + dt / fadeIn)
                entries[k] = e
            } else {
                let fx = OneEuroFilter(minCutoff: 1.2, beta: 0.02, dCutoff: 1.0)
                let fy = OneEuroFilter(minCutoff: 1.2, beta: 0.02, dCutoff: 1.0)
                _ = fx.filter(v.x, t: t)
                _ = fy.filter(v.y, t: t)
                entries[k] = Entry(fx: fx, fy: fy, value: v, lastSeen: t, presence: 0.35)
            }
        }
        for (k, var e) in entries where raw[k] == nil {
            if t - e.lastSeen > hold { e.presence -= dt / fadeOut }
            if e.presence <= 0 {
                entries[k] = nil
            } else {
                entries[k] = e
            }
        }
        var points: [String: Vec2] = [:]
        var presence: [String: Double] = [:]
        for (k, e) in entries {
            points[k] = e.value
            presence[k] = e.presence
        }
        return (points, presence)
    }
}
