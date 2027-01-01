import Foundation

/// Casiez et al. one-euro filter for a scalar signal.
public final class OneEuroFilter: @unchecked Sendable {
    public var minCutoff: Double
    public var beta: Double
    public var dCutoff: Double

    private var xPrev: Double?
    private var dxPrev: Double = 0
    private var tPrev: Double?

    public init(minCutoff: Double = 1.5, beta: Double = 0.007, dCutoff: Double = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
    }

    public func reset() {
        xPrev = nil
        dxPrev = 0
        tPrev = nil
    }

    private static func alpha(cutoff: Double, dt: Double) -> Double {
        let tau = 1.0 / (2.0 * .pi * max(cutoff, 1e-6))
        return 1.0 / (1.0 + tau / max(dt, 1e-6))
    }

    public func filter(_ x: Double, t: Double) -> Double {
        guard let xPrev, let tPrev else {
            self.xPrev = x
            self.tPrev = t
            self.dxPrev = 0
            return x
        }
        let dt = max(1e-6, t - tPrev)
        let dx = (x - xPrev) / dt
        let ad = Self.alpha(cutoff: dCutoff, dt: dt)
        let dxHat = ad * dx + (1.0 - ad) * dxPrev
        let cutoff = minCutoff + beta * abs(dxHat)
        let a = Self.alpha(cutoff: cutoff, dt: dt)
        let xHat = a * x + (1.0 - a) * xPrev
        self.xPrev = xHat
        self.dxPrev = dxHat
        self.tPrev = t
        return xHat
    }
}

public final class PointSmoother: @unchecked Sendable {
    private var filters: [(OneEuroFilter, OneEuroFilter)]

    public init(jointCount: Int = 21) {
        filters = (0..<jointCount).map { _ in (OneEuroFilter(), OneEuroFilter()) }
    }

    public func reset() {
        for (fx, fy) in filters {
            fx.reset()
            fy.reset()
        }
    }

    public func smooth(_ points: [Vec2], t: Double) -> [Vec2] {
        guard points.count == filters.count else { return points }
        return points.enumerated().map { i, p in
            let (fx, fy) = filters[i]
            return Vec2(fx.filter(p.x, t: t), fy.filter(p.y, t: t))
        }
    }
}
