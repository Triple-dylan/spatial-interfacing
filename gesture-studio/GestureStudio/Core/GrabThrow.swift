import Foundation

/// Grab a window with a fist and throw it onto the wall; push an open palm toward
/// the camera to pull it back.
public enum GrabEvent: Equatable, Sendable {
    /// Fist closed; `at` is where the fist is, 0…1 of the camera picture.
    case grab(at: Vec2)
    /// Fist moved while holding.
    case move(to: Vec2)
    /// Flicked toward the wall, pushed toward the camera, or tossed upward.
    case throwToWall
    /// Fist opened without a throw.
    case drop
    /// Open palm pushed toward the camera.
    case pullBack
}

public struct GrabThrowTracker: Sendable {
    /// Travel needed for a flick, as a share of the picture's height, and how fast.
    public var flickFraction = 0.18
    public var flickWindowMs = 260.0
    /// A hand this much bigger than a moment ago moved toward the camera.
    public var pushGrowth = 1.3
    public var pushWindowMs = 360.0
    public var settleMs = 80.0
    public var cooldownMs = 900.0

    private struct Sample: Sendable { var t: Double; var p: Vec2; var size: Double }
    private enum State: Sendable {
        case idle
        case settling(id: Int, since: Double)
        case holding(id: Int, samples: [Sample])
        /// Thrown; waiting for the hand to open before anything else.
        case spent(id: Int)
    }
    private var state: State = .idle
    private var palm: [Int: [Sample]] = [:]
    private var quietUntil = -Double.infinity

    public init() {}

    public var holdingID: Int? {
        if case let .holding(id, _) = state { return id }
        return nil
    }

    /// Hands busy with grabbing (the cursor and strings leave them alone).
    public var busyIDs: Set<Int> {
        switch state {
        case .idle: return []
        case let .settling(id, _), let .holding(id, _), let .spent(id): return [id]
        }
    }

    /// `wallDirection`: which way the wall screen lies from the main screen, in
    /// picture directions (x right, y down); zero if unknown.
    public mutating func update(tracks: [HandTrack], nowMs: Double, viewSize: Vec2, wallDirection: Vec2 = .zero) -> [GrabEvent] {
        var out: [GrabEvent] = []
        let live = tracks.filter { $0.missingMs < 150 }
        func norm(_ p: Vec2) -> Vec2 { Vec2(p.x / max(1, viewSize.x), p.y / max(1, viewSize.y)) }

        switch state {
        case .idle:
            if nowMs >= quietUntil, let f = live.first(where: { HandShape.isFist($0.hand) }) {
                state = .settling(id: f.id, since: nowMs)
            }
        case let .settling(id, since):
            guard let t = live.first(where: { $0.id == id }), HandShape.isFist(t.hand) else {
                state = .idle
                break
            }
            if nowMs - since >= settleMs {
                state = .holding(id: id, samples: [Sample(t: nowMs, p: t.hand.centroid, size: t.hand.handSize)])
                out.append(.grab(at: norm(t.hand.centroid)))
            }
        case let .holding(id, samples):
            guard let t = live.first(where: { $0.id == id }), HandShape.isFist(t.hand) else {
                state = .idle
                out.append(.drop)
                break
            }
            var s = samples
            s.append(Sample(t: nowMs, p: t.hand.centroid, size: t.hand.handSize))
            s.removeAll { nowMs - $0.t > max(flickWindowMs, pushWindowMs) }
            out.append(.move(to: norm(t.hand.centroid)))
            if isThrow(s, nowMs: nowMs, viewSize: viewSize, wallDirection: wallDirection) {
                out.append(.throwToWall)
                state = .spent(id: id)
                quietUntil = nowMs + cooldownMs
            } else {
                state = .holding(id: id, samples: s)
            }
        case let .spent(id):
            if let t = live.first(where: { $0.id == id }), HandShape.isFist(t.hand) { break }
            state = .idle
        }

        // Pull back: an open palm (not the grabbing hand) growing fast toward the camera.
        var nextPalm: [Int: [Sample]] = [:]
        for t in live where !busyIDs.contains(t.id) && !HandShape.isFist(t.hand) && !t.pinching {
            var s = palm[t.id] ?? []
            s.append(Sample(t: nowMs, p: t.hand.centroid, size: t.hand.handSize))
            s.removeAll { nowMs - $0.t > pushWindowMs }
            if nowMs >= quietUntil, let first = s.first, t.hand.handSize >= first.size * pushGrowth,
               Geometry.dist(t.hand.centroid, first.p) < 0.25 * max(1, viewSize.y) {
                out.append(.pullBack)
                quietUntil = nowMs + cooldownMs
                s = []
            }
            nextPalm[t.id] = s
        }
        palm = nextPalm
        return out
    }

    private func isThrow(_ s: [Sample], nowMs: Double, viewSize: Vec2, wallDirection: Vec2) -> Bool {
        guard let last = s.last else { return false }
        // Pushed toward the camera (the wall is usually in front of you).
        if let first = s.first(where: { nowMs - $0.t <= pushWindowMs }), last.size >= first.size * pushGrowth { return true }
        guard let first = s.first(where: { nowMs - $0.t <= flickWindowMs }) else { return false }
        let d = last.p - first.p
        let len = hypot(d.x, d.y)
        guard len >= flickFraction * max(1, viewSize.y) else { return false }
        // Tossed upward, or flicked toward where the wall screen is.
        if d.y < 0, abs(d.y) > 1.2 * abs(d.x) { return true }
        let wl = hypot(wallDirection.x, wallDirection.y)
        if wl > 1e-6 {
            let cosA = (d.x * wallDirection.x + d.y * wallDirection.y) / (len * wl)
            if cosA >= cos(Double.pi * 65 / 180) { return true }
        }
        return false
    }
}
