import Foundation

// Geometry for the X-ray view: where the bones go, in view coordinates.
// Everything here is plain math so it can be tested without a camera.

/// A face, from Vision face landmarks (view coordinates, screen-left eye first).
public struct FaceAnatomy: Equatable, Sendable {
    public var leftEye: Vec2
    public var rightEye: Vec2
    public var mouth: Vec2
    /// 0...1, for fading in when found and out when lost.
    public var opacity: Double = 1

    public init(leftEye: Vec2, rightEye: Vec2, mouth: Vec2, opacity: Double = 1) {
        self.opacity = opacity
        if leftEye.x <= rightEye.x {
            self.leftEye = leftEye
            self.rightEye = rightEye
        } else {
            self.leftEye = rightEye
            self.rightEye = leftEye
        }
        self.mouth = mouth
    }

    public var eyeDistance: Double { Geometry.dist(leftEye, rightEye) }
}

/// Body joints from Vision body pose.
public enum BodyJoint: Int, CaseIterable, Sendable {
    case nose, neck
    case leftShoulder, rightShoulder, leftElbow, rightElbow, leftWrist, rightWrist
    case root, leftHip, rightHip, leftKnee, rightKnee, leftAnkle, rightAnkle
}

/// One person's body joints that Vision found (view coordinates).
public struct BodyAnatomy: Equatable, Sendable {
    public var joints: [BodyJoint: Vec2]
    public var opacity: Double = 1
    public init(joints: [BodyJoint: Vec2], opacity: Double = 1) {
        self.joints = joints
        self.opacity = opacity
    }
    public subscript(_ j: BodyJoint) -> Vec2? { joints[j] }
}

/// Everything the X-ray draws for one moment.
public struct AnatomyFrame: Equatable, Sendable {
    public var faces: [FaceAnatomy]
    public var bodies: [BodyAnatomy]
    public init(faces: [FaceAnatomy] = [], bodies: [BodyAnatomy] = []) {
        self.faces = faces
        self.bodies = bodies
    }
    public static let empty = AnatomyFrame()
    public var isEmpty: Bool { faces.isEmpty && bodies.isEmpty }
}

/// 2-D affine map (x' = a x + b y + tx, y' = c x + d y + ty).
public struct Affine2: Equatable, Sendable {
    public var a, b, c, d, tx, ty: Double

    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }

    public func apply(_ p: Vec2) -> Vec2 {
        Vec2(a * p.x + b * p.y + tx, c * p.x + d * p.y + ty)
    }

    /// Map origin → `o`, (1, 0) → `o + ex`, (0, 1) → `o + ey`.
    public static func frame(origin o: Vec2, ex: Vec2, ey: Vec2) -> Affine2 {
        Affine2(a: ex.x, b: ey.x, c: ex.y, d: ey.y, tx: o.x, ty: o.y)
    }

    /// The map that sends three source points onto three target points.
    public static func mapping(from s: (Vec2, Vec2, Vec2), to t: (Vec2, Vec2, Vec2)) -> Affine2? {
        let sx1 = s.1 - s.0, sx2 = s.2 - s.0
        let det = sx1.x * sx2.y - sx2.x * sx1.y
        guard abs(det) > 1e-9 else { return nil }
        let tx1 = t.1 - t.0, tx2 = t.2 - t.0
        // Solve M * [sx1 sx2] = [tx1 tx2].
        let inv00 = sx2.y / det, inv01 = -sx2.x / det
        let inv10 = -sx1.y / det, inv11 = sx1.x / det
        let a = tx1.x * inv00 + tx2.x * inv10
        let b = tx1.x * inv01 + tx2.x * inv11
        let c = tx1.y * inv00 + tx2.y * inv10
        let d = tx1.y * inv01 + tx2.y * inv11
        let ox = t.0.x - (a * s.0.x + b * s.0.y)
        let oy = t.0.y - (c * s.0.x + d * s.0.y)
        return Affine2(a: a, b: b, c: c, d: d, tx: ox, ty: oy)
    }
}

/// One cubic Bézier piece.
public struct BezierSegment: Equatable, Sendable {
    public var start: Vec2
    public var control1: Vec2
    public var control2: Vec2
    public var end: Vec2
}

public enum Spline {
    /// Smooth curve through `points` (Catmull-Rom turned into cubic Béziers).
    public static func catmullRom(_ points: [Vec2], closed: Bool, tension: Double = 0.5) -> [BezierSegment] {
        let n = points.count
        guard n >= 2 else { return [] }
        let t = tension / 3
        var segments: [BezierSegment] = []
        let count = closed ? n : n - 1
        segments.reserveCapacity(count)
        for i in 0..<count {
            let p1 = points[i]
            let p2 = points[(i + 1) % n]
            let p0 = (closed || i > 0) ? points[(i - 1 + n) % n] : p1
            let p3 = (closed || i + 2 < n) ? points[(i + 2) % n] : p2
            let c1 = p1 + (p2 - p0) * t
            let c2 = p2 - (p3 - p1) * t
            segments.append(BezierSegment(start: p1, control1: c1, control2: c2, end: p2))
        }
        return segments
    }
}

/// Bone outlines. Skull points are in a frame where the eyes sit at (±0.5, 0),
/// the mouth at (0, 1.12) and y points down; the rest are built from joints.
public enum BoneShapes {
    public static let occlusalY = 1.12

    // Right halves (x >= 0), top to bottom; mirrored to make the full outline.
    public static let craniumRight: [Vec2] = pts([
        (0, -1.62), (0.45, -1.56), (0.80, -1.33), (1.02, -0.97), (1.10, -0.52), (1.08, -0.10),
        (1.03, 0.22), (1.07, 0.40), (0.98, 0.56), (0.80, 0.66), (0.62, 0.78), (0.50, 0.92), (0.30, 1.00), (0, 1.02),
    ])
    public static let orbitRight: [Vec2] = pts([
        (0.20, -0.20), (0.42, -0.30), (0.66, -0.28), (0.82, -0.14), (0.85, 0.10), (0.76, 0.28),
        (0.55, 0.34), (0.33, 0.29), (0.21, 0.13), (0.17, -0.04),
    ])
    public static let nasalRight: [Vec2] = pts([
        (0, 0.40), (0.09, 0.47), (0.16, 0.59), (0.20, 0.73), (0.16, 0.84), (0.06, 0.87), (0, 0.83),
    ])
    public static let mandibleOuterRight: [Vec2] = pts([
        (0.93, 0.58), (0.96, 0.78), (0.91, 1.05), (0.82, 1.32), (0.69, 1.52), (0.50, 1.69), (0.27, 1.81), (0, 1.87),
    ])
    public static let mandibleInnerRight: [Vec2] = pts([
        (0, 1.31), (0.22, 1.30), (0.46, 1.27), (0.64, 1.20), (0.74, 0.98), (0.79, 0.78), (0.82, 0.62),
    ])
    public static let zygomaRight: [Vec2] = pts([
        (0.66, 0.30), (0.86, 0.34), (1.04, 0.42), (0.98, 0.52), (0.80, 0.50), (0.64, 0.44),
    ])
    public static let nasalBone: [Vec2] = pts([(-0.06, 0.0), (0.06, 0.0), (0.1, 0.38), (0, 0.42), (-0.1, 0.38)])
    public static let suture: [Vec2] = pts([(0, -1.62), (0.05, -1.3), (-0.04, -1.0), (0.03, -0.7)])

    /// (centre x, width, crown height, root length), centre outwards.
    public static let upperTeeth: [(Double, Double, Double, Double)] = [
        (0.07, 0.13, 0.18, 0.30), (0.195, 0.11, 0.16, 0.27), (0.31, 0.105, 0.17, 0.36),
        (0.405, 0.085, 0.14, 0.24), (0.48, 0.075, 0.13, 0.22), (0.56, 0.085, 0.12, 0.2),
    ]
    public static let lowerTeeth: [(Double, Double, Double, Double)] = [
        (0.05, 0.095, 0.15, 0.26), (0.145, 0.095, 0.15, 0.26), (0.245, 0.1, 0.15, 0.3),
        (0.34, 0.085, 0.13, 0.24), (0.42, 0.08, 0.12, 0.22), (0.51, 0.09, 0.11, 0.2),
    ]

    static func pts(_ raw: [(Double, Double)]) -> [Vec2] { raw.map { Vec2($0.0, $0.1) } }

    public static func mirrored(_ p: [Vec2]) -> [Vec2] { p.map { Vec2(-$0.x, $0.y) } }

    /// Right half (first and last points on the centre line) → full closed outline.
    public static func fullLoop(_ right: [Vec2]) -> [Vec2] {
        guard right.count > 2 else { return right }
        return right + right[1..<(right.count - 1)].reversed().map { Vec2(-$0.x, $0.y) }
    }

    public static var mandible: [Vec2] {
        let outer = mandibleOuterRight + mandibleOuterRight.dropLast().reversed().map { Vec2(-$0.x, $0.y) }
        let innerLR = mandibleInnerRight.reversed().map { Vec2(-$0.x, $0.y) } + mandibleInnerRight.dropFirst()
        return outer + innerLR
    }

    /// The skull frame for a face: eyes at (±0.5, 0), mouth at (0, 1.12).
    public static func skullFrame(_ face: FaceAnatomy) -> Affine2? {
        Affine2.mapping(
            from: (Vec2(-0.5, 0), Vec2(0.5, 0), Vec2(0, occlusalY)),
            to: (face.leftEye, face.rightEye, face.mouth)
        )
    }

    /// Crown and root outline of one tooth (skull frame).
    public static func tooth(centerX: Double, width w: Double, crown h: Double, root: Double, upper: Bool)
        -> (crown: [Vec2], root: [Vec2]) {
        let x = centerX
        let y0 = upper ? occlusalY - 0.005 : occlusalY + 0.005
        let d: Double = upper ? -1 : 1
        let gap = w * 0.06
        let crown = [
            Vec2(x - w / 2 + gap, y0 + d * 0.01), Vec2(x - w / 2 + gap * 0.6, y0 + d * h * 0.55),
            Vec2(x - w * 0.38, y0 + d * h), Vec2(x + w * 0.38, y0 + d * h),
            Vec2(x + w / 2 - gap * 0.6, y0 + d * h * 0.55), Vec2(x + w / 2 - gap, y0 + d * 0.01),
        ]
        let rootPts = [
            Vec2(x - w * 0.34, y0 + d * h * 0.9), Vec2(x - w * 0.16, y0 + d * (h + root)),
            Vec2(x + w * 0.16, y0 + d * (h + root)), Vec2(x + w * 0.34, y0 + d * h * 0.9),
        ]
        return (crown, rootPts)
    }

    /// Long bone outline: a narrow shaft with rounded, wider ends (like a real femur or finger bone).
    public static func longBone(from a: Vec2, to b: Vec2, width w: Double, knob: Double = 1.7) -> [Vec2] {
        let delta = b - a
        let len = Geometry.dist(a, b)
        guard len > 1e-3 else { return [] }
        let u = delta * (1 / len)
        let n = Vec2(-u.y, u.x)
        func P(_ t: Double, _ s: Double) -> Vec2 { a + u * t + n * s }
        let hw = w / 2
        let kw = hw * knob
        let e = min(len * 0.18, kw * 1.6)
        return [
            P(0, -kw * 0.55), P(e * 0.5, -kw), P(e, -hw * 1.05), P(len * 0.5, -hw * 0.9), P(len - e, -hw * 1.05),
            P(len - e * 0.5, -kw), P(len, -kw * 0.55), P(len + kw * 0.25, 0), P(len, kw * 0.55),
            P(len - e * 0.5, kw), P(len - e, hw * 1.05), P(len * 0.5, hw * 0.9), P(e, hw * 1.05),
            P(e * 0.5, kw), P(0, kw * 0.55), P(-kw * 0.25, 0),
        ]
    }

    /// A vertebra (body with side wings) between `top` and `bottom`, `width` across.
    public static func vertebra(top: Vec2, bottom: Vec2, width: Double, wings: Double = 0.78) -> [Vec2] {
        let len = Geometry.dist(top, bottom)
        guard len > 1e-3 else { return [] }
        let u = (bottom - top) * (1 / len)
        let n = Vec2(-u.y, u.x)
        let c = Geometry.midpoint(top, bottom)
        let raw: [(Double, Double)] = [
            (-0.42, -0.5), (0.42, -0.5), (0.5, -0.1), (wings, -0.02), (wings, 0.2), (0.5, 0.22), (0.45, 0.5),
            (-0.45, 0.5), (-0.5, 0.22), (-wings, 0.2), (-wings, -0.02), (-0.5, -0.1),
        ]
        return raw.map { c + n * ($0.0 * width) + u * ($0.1 * len) }
    }

    /// Ellipse points (for carpals, kneecaps, joint heads).
    public static func ellipse(center: Vec2, axis: Vec2, rx: Double, ry: Double, count: Int = 14) -> [Vec2] {
        let len = max(1e-6, (axis.x * axis.x + axis.y * axis.y).squareRoot())
        let u = axis * (1 / len)
        let n = Vec2(-u.y, u.x)
        return (0..<count).map { i in
            let t = Double(i) / Double(count) * 2 * .pi
            return center + u * (cos(t) * rx) + n * (sin(t) * ry)
        }
    }
}

/// Smooths every landmark over time so bones glide instead of jitter, and
/// fades each face and body in when it's found and out when it's lost.
public final class AnatomySmoother: @unchecked Sendable {
    private var filters: [String: (OneEuroFilter, OneEuroFilter, Double)] = [:]
    public var minCutoff = 1.2
    public var beta = 0.02
    public var fadeIn = 0.2
    public var fadeOut = 0.35
    private var faces: [Int: (face: FaceAnatomy, first: Double, last: Double)] = [:]
    private var bodies: [Int: (body: BodyAnatomy, first: Double, last: Double)] = [:]

    public init() {}

    public func reset() {
        filters.removeAll()
        faces.removeAll()
        bodies.removeAll()
    }

    /// What to draw at time `t`, with fades applied.
    public func current(t: Double) -> AnatomyFrame {
        func alpha(first: Double, last: Double) -> Double {
            let appear = Geometry.clamp((t - first) / fadeIn, 0, 1)
            let gone = Geometry.clamp(1 - max(0, t - last - 0.05) / fadeOut, 0, 1)
            return appear * gone
        }
        var out = AnatomyFrame()
        for key in faces.keys.sorted() {
            guard let e = faces[key] else { continue }
            let a = alpha(first: e.first, last: e.last)
            if a <= 0.001 { if t - e.last > fadeOut { faces[key] = nil }; continue }
            var f = e.face
            f.opacity = a
            out.faces.append(f)
        }
        for key in bodies.keys.sorted() {
            guard let e = bodies[key] else { continue }
            let a = alpha(first: e.first, last: e.last)
            if a <= 0.001 { if t - e.last > fadeOut { bodies[key] = nil }; continue }
            var b = e.body
            b.opacity = a
            out.bodies.append(b)
        }
        return out
    }

    public func smooth(_ key: String, _ p: Vec2, t: Double) -> Vec2 {
        let f = filters[key] ?? (OneEuroFilter(minCutoff: minCutoff, beta: beta), OneEuroFilter(minCutoff: minCutoff, beta: beta), t)
        filters[key] = (f.0, f.1, t)
        return Vec2(f.0.filter(p.x, t: t), f.1.filter(p.y, t: t))
    }

    /// Forget points not seen for a while, so a person who comes back doesn't slide in from the old spot.
    public func prune(olderThan age: Double, now: Double) {
        filters = filters.filter { now - $0.value.2 <= age }
    }

    public func smooth(_ frame: AnatomyFrame, t: Double) -> AnatomyFrame {
        var out = AnatomyFrame()
        for (i, face) in frame.faces.enumerated() {
            let f = FaceAnatomy(
                leftEye: smooth("f\(i)le", face.leftEye, t: t),
                rightEye: smooth("f\(i)re", face.rightEye, t: t),
                mouth: smooth("f\(i)m", face.mouth, t: t)
            )
            let first = faces[i].map { t - $0.last > fadeOut ? t : $0.first } ?? t
            faces[i] = (f, first, t)
            out.faces.append(f)
        }
        for (i, body) in frame.bodies.enumerated() {
            var joints: [BodyJoint: Vec2] = [:]
            for (j, p) in body.joints {
                joints[j] = smooth("b\(i)j\(j.rawValue)", p, t: t)
            }
            let b = BodyAnatomy(joints: joints)
            let first = bodies[i].map { t - $0.last > fadeOut ? t : $0.first } ?? t
            bodies[i] = (b, first, t)
            out.bodies.append(b)
        }
        prune(olderThan: 0.6, now: t)
        return out
    }
}
