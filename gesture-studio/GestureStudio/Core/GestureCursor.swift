import Foundation

/// Drives the Mac's real cursor from your hand: point to move it, quick pinch to
/// click, pinch and hold to press and drag.
///
/// Layers, in order, each there to make the cursor land where you mean:
/// 1. Bad frames are skipped: a hand the camera is unsure of, one it only
///    guessed (coasting through a dropout), or one whose size jumps (a misread)
///    holds the cursor still instead of letting it jump.
/// 2. A steady anchor: the average of the index knuckle, index middle joint and
///    middle knuckle, taken from the raw (unsmoothed) camera points.
/// 3. One speed-aware filter (One Euro) in screen points: smooth when slow,
///    no lag when fast. It's the only smoothing between camera and cursor.
/// 4. Precision: slow hand moves move the cursor less (like a trackpad), fast
///    moves cross the screen, and the cursor is eased back onto where your hand
///    points whenever you move quickly, so it never drifts away for good.
/// 5. Stillness: once your hand rests, the cursor locks until you really move.
/// 6. Click lock: the moment your thumb and index start closing, the cursor
///    freezes, so the pinch itself can't drag it off the button.
/// 7. Lead: on fast moves the cursor runs slightly ahead of your hand to make
///    up for the camera's delay.
public struct GestureCursor: Sendable {
    public enum Mouse: Equatable, Sendable {
        case click
        case down
        case up
    }

    /// Part of the camera picture (each side) you don't need to reach: the middle
    /// of the picture covers the whole screen.
    public var margin = 0.15
    /// Your own reach, from pointing at the screen corners (replaces `margin`).
    public var calibration: CursorCalibration?
    /// Pinch held this long becomes a press-and-drag instead of a click.
    public var holdMs = 380.0
    /// Screen size in points; set by the app from the main display.
    public var screen = Vec2(1920, 1080)

    // Tuning (screen points and seconds).
    public var minConfidence = 0.5
    public var slowGain = 0.4
    public var slowSpeed = 80.0
    public var fastSpeed = 900.0
    public var stillSpeed = 20.0
    /// A hand that stays inside this circle (screen points) this long is resting.
    public var restRadius = 7.0
    public var stillAfterMs = 130.0
    /// How far a resting hand must move to get the cursor going again.
    public var stillBreakout = 9.0
    public var leadSeconds = 0.04

    public private(set) var pointerID: Int?
    /// Where the cursor should be, 0…1 across the screen.
    public private(set) var target: Vec2?
    /// How fast the target is moving, 0…1 screens per second (for smooth drawing
    /// between camera frames).
    public private(set) var velocity = Vec2.zero
    public private(set) var dragging = false
    /// The cursor is frozen for a click that's starting.
    public private(set) var clickLocked = false
    /// The cursor is resting.
    public private(set) var still = false
    /// Frames skipped as unreliable since the pointer was chosen.
    public private(set) var skippedFrames = 0

    private var pinchStartMs: Double?
    private let fx = OneEuroFilter(minCutoff: 1.0, beta: 0.015, dCutoff: 1.0)
    private let fy = OneEuroFilter(minCutoff: 1.0, beta: 0.015, dCutoff: 1.0)
    private var handPoint: Vec2?        // filtered absolute, screen points
    private var cursor: Vec2?           // precision-mapped, screen points
    private var lastMs: Double?
    private var speed = 0.0             // screen points per second (smoothed)
    private var cursorVelocity = Vec2.zero
    private var restCenter: Vec2?
    private var restSinceMs = 0.0
    private var stillPoint: Vec2?
    private var stillHand: Vec2?
    private var lockPoint: Vec2?
    private var lockSinceMs = 0.0
    private var lastRatio: Double?
    private var lastSize: Double?

    public init() {}

    public mutating func reset() {
        pointerID = nil
        target = nil
        velocity = .zero
        dragging = false
        clickLocked = false
        still = false
        skippedFrames = 0
        pinchStartMs = nil
        restartPointer()
    }

    private mutating func restartPointer() {
        fx.reset()
        fy.reset()
        handPoint = nil
        cursor = nil
        lastMs = nil
        speed = 0
        cursorVelocity = .zero
        restCenter = nil
        stillPoint = nil
        stillHand = nil
        still = false
        lockPoint = nil
        clickLocked = false
        lastRatio = nil
        lastSize = nil
    }

    /// The steady part of a pointing hand, from the raw camera points.
    public static func anchor(_ hand: ObservedHand) -> Vec2 {
        let a = hand.rawJoint(.indexMCP), b = hand.rawJoint(.indexPIP), c = hand.rawJoint(.middleMCP)
        return Vec2(a.x * 0.4 + b.x * 0.3 + c.x * 0.3, a.y * 0.4 + b.y * 0.3 + c.y * 0.3)
    }

    /// Camera-view point → 0…1 screen position.
    public func normalized(_ p: Vec2, viewSize: Vec2) -> Vec2 {
        let u = Vec2(p.x / max(1, viewSize.x), p.y / max(1, viewSize.y))
        if let calibration { return calibration.map(u) }
        let span = max(0.05, 1 - 2 * margin)
        return Vec2(
            Geometry.clamp((u.x - margin) / span, 0, 1),
            Geometry.clamp((u.y - margin) / span, 0, 1)
        )
    }

    /// Where the hand points in 0…1 camera coordinates (for calibrating).
    public static func cameraPoint(_ hand: ObservedHand, viewSize: Vec2) -> Vec2 {
        let a = anchor(hand)
        return Vec2(a.x / max(1, viewSize.x), a.y / max(1, viewSize.y))
    }

    private static func smoothstep(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
        let t = Geometry.clamp((x - lo) / max(1e-9, hi - lo), 0, 1)
        return t * t * (3 - 2 * t)
    }

    private func clampToScreen(_ p: Vec2) -> Vec2 {
        Vec2(Geometry.clamp(p.x, 0, screen.x), Geometry.clamp(p.y, 0, screen.y))
    }

    /// Is this frame's hand worth following?
    private mutating func reliable(_ t: HandTrack) -> Bool {
        guard t.missingMs <= 0, t.hand.confidence >= minConfidence else { return false }
        let size = Geometry.dist(t.hand.rawJoint(.wrist), t.hand.rawJoint(.middleMCP))
        defer { lastSize = size }
        if let last = lastSize, last > 1, abs(size / last - 1) > 0.45 { return false }
        return true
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
            restartPointer()
            skippedFrames = 0
            if let p = pointer {
                pointerID = p.id
            } else {
                pointerID = nil
                velocity = .zero
                return out
            }
        }
        guard let hand = pointer else { return out }

        if reliable(hand) {
            move(hand, nowMs: nowMs, viewSize: viewSize)
        } else {
            skippedFrames += 1
            velocity = .zero
        }

        if hand.pinching {
            if pinchStartMs == nil, !dragging { pinchStartMs = nowMs }
            if let s = pinchStartMs, !dragging, nowMs - s >= holdMs {
                out.append(.down)
                dragging = true
                pinchStartMs = nil
                // The drag follows the hand from where the click was locked.
                clickLocked = false
                lockPoint = nil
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

    private mutating func move(_ hand: HandTrack, nowMs: Double, viewSize: Vec2) {
        let n = normalized(Self.anchor(hand.hand), viewSize: viewSize)
        let t = nowMs / 1000
        let raw = Vec2(n.x * screen.x, n.y * screen.y)
        let h = Vec2(fx.filter(raw.x, t: t), fy.filter(raw.y, t: t))
        let dt = max(1e-3, (lastMs.map { nowMs - $0 } ?? 33) / 1000)
        lastMs = nowMs

        guard let prevHand = handPoint, var c = cursor else {
            handPoint = h
            cursor = clampToScreen(h)
            publish(clampToScreen(h), velocity: .zero)
            return
        }
        handPoint = h
        let d = h - prevHand
        let instSpeed = Geometry.dist(h, prevHand) / dt
        speed = speed * 0.5 + instSpeed * 0.5

        // Precision: slow moves count for less; fast moves count fully.
        let fast = Self.smoothstep(speed, slowSpeed, fastSpeed)
        let gain = slowGain + (1 - slowGain) * fast
        let before = c
        c = c + d * gain
        // Ease back onto where the hand points while moving (never while resting).
        let pull = 0.02 + 0.23 * Self.smoothstep(speed, 150, 1200)
        if speed > stillSpeed { c = c + (h - c) * pull }
        c = clampToScreen(c)
        cursor = c
        let v = (c - before) * (1 / dt)
        cursorVelocity = cursorVelocity * 0.5 + v * 0.5

        // Click lock: thumb and index closing (or already pinched, before a drag).
        let ratio = GestureClassifier.pinchRatio(joints: hand.hand.rawJoints)
        let closing = lastRatio.map { ($0 - ratio) / dt } ?? 0
        lastRatio = ratio
        let near = ratio < PinchConstants.pinchOff + 0.07
        let wantsLock = !dragging && (hand.pinching || (near && closing > 0.5) || ratio < PinchConstants.pinchOn + 0.04)
        if wantsLock, lockPoint == nil {
            lockPoint = stillPoint ?? target.map { Vec2($0.x * screen.x, $0.y * screen.y) } ?? c
            lockSinceMs = nowMs
        }
        if let lp = lockPoint {
            let opening = ratio > PinchConstants.pinchOff + 0.1
            let staleAlarm = !hand.pinching && nowMs - lockSinceMs > 450
            let movedAway = !hand.pinching && Geometry.dist(h, lp) > 90
            if dragging || (!hand.pinching && (opening || staleAlarm || movedAway)) {
                lockPoint = nil
                // Carry on from the locked spot, not from where the hand wandered.
                if !dragging { cursor = lp }
            }
        }
        clickLocked = lockPoint != nil
        if let lp = lockPoint {
            publish(lp, velocity: .zero)
            return
        }

        // Stillness: a hand that stays in a small circle for a moment is resting.
        if let rc = restCenter, Geometry.dist(h, rc) <= restRadius {
            if nowMs - restSinceMs >= stillAfterMs, stillPoint == nil {
                stillPoint = cursor
                stillHand = h
            }
        } else {
            restCenter = h
            restSinceMs = nowMs
        }
        if let sp = stillPoint, let sh = stillHand {
            if Geometry.dist(h, sh) > stillBreakout {
                stillPoint = nil
                stillHand = nil
                restCenter = h
                restSinceMs = nowMs
            } else {
                still = true
                publish(sp, velocity: .zero)
                return
            }
        }
        still = false

        // Lead a little on fast moves to make up for the camera's delay.
        let lead = speed > 350 ? leadSeconds * Self.smoothstep(speed, 350, 1200) : 0
        publish(clampToScreen((cursor ?? c) + cursorVelocity * lead), velocity: cursorVelocity)
    }

    private mutating func publish(_ p: Vec2, velocity v: Vec2) {
        target = Vec2(Geometry.clamp(p.x / max(1, screen.x), 0, 1), Geometry.clamp(p.y / max(1, screen.y), 0, 1))
        velocity = Vec2(v.x / max(1, screen.x), v.y / max(1, screen.y))
    }
}

/// Your reach, learned by pointing at the four screen corners: maps where your
/// hand is in the camera picture (0…1) to where on the screen it means (0…1).
public struct CursorCalibration: Codable, Equatable, Sendable {
    /// Camera points for top-left, top-right, bottom-right, bottom-left.
    public var corners: [Vec2]
    /// The targets sat this far in from each screen edge (0…1).
    public var inset: Double

    /// Where the four targets are drawn, 0…1 across the screen.
    public static func targets(inset: Double = CursorCalibration.defaultInset) -> [Vec2] {
        [Vec2(inset, inset), Vec2(1 - inset, inset), Vec2(1 - inset, 1 - inset), Vec2(inset, 1 - inset)]
    }

    public static let defaultInset = 0.06

    public init?(corners: [Vec2], inset: Double = CursorCalibration.defaultInset) {
        guard corners.count == 4 else { return nil }
        // The four points must make a real, non-folded shape.
        let area = Self.area(corners)
        guard abs(area) > 0.004 else { return nil }
        self.corners = corners
        self.inset = inset
    }

    static func area(_ p: [Vec2]) -> Double {
        var s = 0.0
        for i in 0..<p.count {
            let a = p[i], b = p[(i + 1) % p.count]
            s += a.x * b.y - b.x * a.y
        }
        return s / 2
    }

    /// Inverse bilinear map: finds (u, v) so the corner-blend equals `p`.
    public func map(_ p: Vec2) -> Vec2 {
        let p0 = corners[0], p1 = corners[1], p2 = corners[2], p3 = corners[3]
        var u = 0.5, v = 0.5
        for _ in 0..<8 {
            let top = p0 + (p1 - p0) * u
            let bottom = p3 + (p2 - p3) * u
            let q = top + (bottom - top) * v
            let du = (p1 - p0) * (1 - v) + (p2 - p3) * v
            let dv = bottom - top
            let r = p - q
            let det = du.x * dv.y - du.y * dv.x
            guard abs(det) > 1e-9 else { break }
            u += (r.x * dv.y - r.y * dv.x) / det
            v += (du.x * r.y - du.y * r.x) / det
        }
        let span = 1 - 2 * inset
        return Vec2(Geometry.clamp(inset + span * u, 0, 1), Geometry.clamp(inset + span * v, 0, 1))
    }
}

/// Learning your reach: hold your pointing hand still on each of four targets
/// near the screen corners for about a second.
public struct CalibrationRun: Sendable {
    public var holdMs = 900.0
    /// How still "still" is, in camera units (0…1 of the picture).
    public var radius = 0.012
    public private(set) var step = 0
    public private(set) var captured: [Vec2] = []
    /// 0…1 while the current target is being held.
    public private(set) var progress = 0.0
    private var recent: [(t: Double, p: Vec2)] = []

    public init() {}

    public var finished: Bool { step >= 4 }

    /// Returns the calibration once all four targets are done.
    public mutating func update(tracks: [HandTrack], nowMs: Double, viewSize: Vec2) -> CursorCalibration? {
        guard !finished else { return nil }
        guard let hand = tracks.first(where: { $0.missingMs <= 0 && $0.hand.confidence >= 0.5 && !$0.pinching }) else {
            recent.removeAll()
            progress = 0
            return nil
        }
        let p = GestureCursor.cameraPoint(hand.hand, viewSize: viewSize)
        recent.append((nowMs, p))
        recent.removeAll { nowMs - $0.t > holdMs }
        let steady = recent.allSatisfy { Geometry.dist($0.p, p) <= radius * 2 }
        if !steady {
            // Start the hold over from the newest point.
            recent = [(nowMs, p)]
            progress = 0
            return nil
        }
        let span = nowMs - (recent.first?.t ?? nowMs)
        progress = Geometry.clamp(span / holdMs, 0, 1)
        let mean = recent.reduce(Vec2.zero) { $0 + $1.p } * (1 / Double(recent.count))
        // Each corner must be somewhere new, so one resting hand can't fill them all.
        let fresh = captured.allSatisfy { Geometry.dist($0, mean) > 0.08 }
        guard span >= holdMs * 0.97, recent.count >= 6, fresh else {
            if !fresh { progress = 0 }
            return nil
        }
        captured.append(mean)
        step += 1
        recent.removeAll()
        progress = 0
        return finished ? CursorCalibration(corners: captured) : nil
    }
}

extension Vec2: Codable {
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        self.init(try c.decode(Double.self), try c.decode(Double.self))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(x)
        try c.encode(y)
    }
}
