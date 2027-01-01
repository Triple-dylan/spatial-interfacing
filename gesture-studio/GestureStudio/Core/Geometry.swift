import Foundation

public enum Geometry {
    public static func dist(_ a: Vec2, _ b: Vec2) -> Double {
        hypot(a.x - b.x, a.y - b.y)
    }

    public static func midpoint(_ a: Vec2, _ b: Vec2) -> Vec2 {
        Vec2((a.x + b.x) * 0.5, (a.y + b.y) * 0.5)
    }

    public static func clamp(_ value: Double, _ lo: Double, _ hi: Double) -> Double {
        min(hi, max(lo, value))
    }

    public static func pointInRect(_ p: Vec2, _ rect: CGRectLike) -> Bool {
        p.x >= rect.x && p.x <= rect.x + rect.w && p.y >= rect.y && p.y <= rect.y + rect.h
    }

    public static func expandRect(_ rect: CGRectLike, pad: Double) -> CGRectLike {
        CGRectLike(x: rect.x - pad, y: rect.y - pad, w: rect.w + 2 * pad, h: rect.h + 2 * pad)
    }

    public static func normalizeRect(
        x0: Double, y0: Double, x1: Double, y1: Double, minSize: Double = 48
    ) -> CGRectLike {
        let left = min(x0, x1)
        let top = min(y0, y1)
        let right = max(x0, x1)
        let bottom = max(y0, y1)
        return CGRectLike(
            x: left,
            y: top,
            w: max(minSize, right - left),
            h: max(minSize, bottom - top)
        )
    }

    public static func segmentsIntersect(_ p1: Vec2, _ p2: Vec2, _ q1: Vec2, _ q2: Vec2) -> Bool {
        func orient(_ a: Vec2, _ b: Vec2, _ c: Vec2) -> Double {
            (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        }
        func onSegment(_ a: Vec2, _ b: Vec2, _ c: Vec2) -> Bool {
            min(a.x, b.x) - 1e-9 <= c.x && c.x <= max(a.x, b.x) + 1e-9
                && min(a.y, b.y) - 1e-9 <= c.y && c.y <= max(a.y, b.y) + 1e-9
        }

        let o1 = orient(p1, p2, q1)
        let o2 = orient(p1, p2, q2)
        let o3 = orient(q1, q2, p1)
        let o4 = orient(q1, q2, p2)

        if (abs(o1) < 1e-12 && onSegment(p1, p2, q1)) || (abs(o2) < 1e-12 && onSegment(p1, p2, q2)) {
            return true
        }
        if (abs(o3) < 1e-12 && onSegment(q1, q2, p1)) || (abs(o4) < 1e-12 && onSegment(q1, q2, p2)) {
            return true
        }
        return (o1 > 0) != (o2 > 0) && (o3 > 0) != (o4 > 0)
    }

    public static func fingertipCrossesString(
        prevTip: Vec2, tip: Vec2, stringA: Vec2, stringB: Vec2
    ) -> Bool {
        if prevTip == tip { return false }
        return segmentsIntersect(prevTip, tip, stringA, stringB)
    }

    /// Where segment p1→p2 crosses q1→q2, as the fraction along q1→q2 (0...1), or nil.
    public static func crossingFraction(_ p1: Vec2, _ p2: Vec2, _ q1: Vec2, _ q2: Vec2) -> Double? {
        let r = p2 - p1
        let s = q2 - q1
        let denom = r.x * s.y - r.y * s.x
        guard abs(denom) > 1e-9 else { return nil }
        let qp = q1 - p1
        let t = (qp.x * s.y - qp.y * s.x) / denom
        let u = (qp.x * r.y - qp.y * r.x) / denom
        guard t >= -1e-9, t <= 1 + 1e-9, u >= -1e-9, u <= 1 + 1e-9 else { return nil }
        return clamp(u, 0, 1)
    }

    /// Signed distance of `p` from the line a→b (positive on the left of a→b).
    public static func signedDistanceToLine(_ p: Vec2, _ a: Vec2, _ b: Vec2) -> Double {
        let d = b - a
        let len = max(dist(a, b), 1e-9)
        return (d.x * (p.y - a.y) - d.y * (p.x - a.x)) / len
    }

    /// Fraction along a→b of the point on the line closest to `p` (not clamped).
    public static func projectionFraction(_ p: Vec2, _ a: Vec2, _ b: Vec2) -> Double {
        let ab = b - a
        let denom = ab.x * ab.x + ab.y * ab.y
        guard denom > 1e-9 else { return 0 }
        return ((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / denom
    }

    public static func closestPointOnSegment(_ p: Vec2, _ a: Vec2, _ b: Vec2) -> Vec2 {
        let ab = b - a
        let denom = ab.x * ab.x + ab.y * ab.y
        if denom <= 1e-9 { return a }
        let t = clamp(((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / denom, 0, 1)
        return a + ab * t
    }

    public static func distToSegment(_ p: Vec2, _ a: Vec2, _ b: Vec2) -> Double {
        dist(p, closestPointOnSegment(p, a, b))
    }

    public static func trashZoneRect(width: Double, height: Double, size: Double = 110) -> CGRectLike {
        CGRectLike(x: width - size - 18, y: height - size - 18, w: size, h: size)
    }

    public static func inTrashZone(_ p: Vec2, width: Double, height: Double, size: Double = 110) -> Bool {
        pointInRect(p, trashZoneRect(width: width, height: height, size: size))
    }

    public static func rectHitsTrash(_ rect: CGRectLike, width: Double, height: Double) -> Bool {
        let cx = rect.x + rect.w * 0.5
        let cy = rect.y + rect.h * 0.5
        return inTrashZone(Vec2(cx, cy), width: width, height: height)
            || inTrashZone(Vec2(rect.x + rect.w, rect.y + rect.h), width: width, height: height)
    }

    public enum Corner: String, CaseIterable, Sendable {
        case nw, ne, sw, se

        public var opposite: Corner {
            switch self {
            case .nw: return .se
            case .ne: return .sw
            case .sw: return .ne
            case .se: return .nw
            }
        }
    }

    public enum Edge: String, CaseIterable, Sendable {
        case n, s, w, e
    }

    public static func cornerPoint(_ rect: CGRectLike, _ corner: Corner) -> Vec2 {
        switch corner {
        case .nw: return Vec2(rect.x, rect.y)
        case .ne: return Vec2(rect.x + rect.w, rect.y)
        case .sw: return Vec2(rect.x, rect.y + rect.h)
        case .se: return Vec2(rect.x + rect.w, rect.y + rect.h)
        }
    }

    public static func hitCorner(_ p: Vec2, _ rect: CGRectLike, threshold: Double = 20) -> Corner? {
        var best: Corner?
        var bestD = threshold
        for c in Corner.allCases {
            let d = dist(p, cornerPoint(rect, c))
            if d <= bestD {
                best = c
                bestD = d
            }
        }
        return best
    }

    public static func hitEdge(_ p: Vec2, _ rect: CGRectLike, threshold: Double = 20) -> Edge? {
        if !pointInRect(p, expandRect(rect, pad: threshold)) { return nil }
        let dists: [(Edge, Double)] = [
            (.n, abs(p.y - rect.y)),
            (.s, abs(p.y - (rect.y + rect.h))),
            (.w, abs(p.x - rect.x)),
            (.e, abs(p.x - (rect.x + rect.w))),
        ]
        guard let (name, d) = dists.min(by: { $0.1 < $1.1 }), d <= threshold else { return nil }
        let inset = CGRectLike(
            x: rect.x + threshold,
            y: rect.y + threshold,
            w: max(0, rect.w - 2 * threshold),
            h: max(0, rect.h - 2 * threshold)
        )
        if pointInRect(p, inset) { return nil }
        return name
    }

    public static func resizeRectFromCorner(
        _ rect: CGRectLike, corner: Corner, point: Vec2, minSize: Double = 48
    ) -> CGRectLike {
        let fixed = cornerPoint(rect, corner.opposite)
        return normalizeRect(x0: fixed.x, y0: fixed.y, x1: point.x, y1: point.y, minSize: minSize)
    }

    public static func resizeRectFromEdge(
        _ rect: CGRectLike, edge: Edge, point: Vec2, minSize: Double = 48
    ) -> CGRectLike {
        switch edge {
        case .n:
            let bottom = rect.y + rect.h
            let top = min(point.y, bottom - minSize)
            return CGRectLike(x: rect.x, y: top, w: rect.w, h: bottom - top)
        case .s:
            let top = rect.y
            let bottom = max(point.y, top + minSize)
            return CGRectLike(x: rect.x, y: top, w: rect.w, h: bottom - top)
        case .w:
            let right = rect.x + rect.w
            let left = min(point.x, right - minSize)
            return CGRectLike(x: left, y: rect.y, w: right - left, h: rect.h)
        case .e:
            let left = rect.x
            let right = max(point.x, left + minSize)
            return CGRectLike(x: left, y: rect.y, w: right - left, h: rect.h)
        }
    }

    public static func springToward(
        current: CGRectLike, target: CGRectLike, amount: Double = 0.35
    ) -> CGRectLike {
        CGRectLike(
            x: current.x + (target.x - current.x) * amount,
            y: current.y + (target.y - current.y) * amount,
            w: current.w + (target.w - current.w) * amount,
            h: current.h + (target.h - current.h) * amount
        )
    }

    public static func screenDiagonal(width: Double, height: Double) -> Double {
        hypot(width, height)
    }
}

public struct CGRectLike: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    public var center: Vec2 { Vec2(x + w * 0.5, y + h * 0.5) }
    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + w }
    public var maxY: Double { y + h }
}
