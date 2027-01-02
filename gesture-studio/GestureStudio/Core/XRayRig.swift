import Foundation

/// 2D affine map, same convention as CGAffineTransform:
/// x' = a·x + c·y + tx,  y' = b·x + d·y + ty.
public struct Affine2: Equatable, Sendable {
    public var a, b, c, d, tx, ty: Double

    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }

    public static let identity = Affine2(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

    public func apply(_ p: Vec2) -> Vec2 {
        Vec2(a * p.x + c * p.y + tx, b * p.x + d * p.y + ty)
    }

    /// Linear part only (for directions).
    public func applyLinear(_ v: Vec2) -> Vec2 {
        Vec2(a * v.x + c * v.y, b * v.x + d * v.y)
    }

    public var determinant: Double { a * d - b * c }

    /// Exact map of three source points onto three destination points.
    public static func fromTriangles(_ s: [Vec2], _ t: [Vec2]) -> Affine2? {
        guard s.count == 3, t.count == 3 else { return nil }
        let det = s[0].x * (s[1].y - s[2].y) - s[0].y * (s[1].x - s[2].x) + (s[1].x * s[2].y - s[2].x * s[1].y)
        guard abs(det) > 1e-9 else { return nil }
        func solve(_ v0: Double, _ v1: Double, _ v2: Double) -> (Double, Double, Double) {
            // Solve [x y 1]·(p, q, r) = v for the three points (Cramer's rule).
            let p = (v0 * (s[1].y - s[2].y) - s[0].y * (v1 - v2) + (v1 * s[2].y - v2 * s[1].y)) / det
            let q = (s[0].x * (v1 - v2) - v0 * (s[1].x - s[2].x) + (s[1].x * v2 - s[2].x * v1)) / det
            let r = (s[0].x * (s[1].y * v2 - s[2].y * v1) - s[0].y * (s[1].x * v2 - s[2].x * v1)
                + v0 * (s[1].x * s[2].y - s[2].x * s[1].y)) / det
            return (p, q, r)
        }
        let (a, c, tx) = solve(t[0].x, t[1].x, t[2].x)
        let (b, d, ty) = solve(t[0].y, t[1].y, t[2].y)
        return Affine2(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
    }

    /// Maps the bone axis a0→a1 onto p0→p1. Along the axis the bone stretches to fit;
    /// across it, it scales by `cross` so a bone seen end-on stays its real thickness.
    public static func bone(from a0: Vec2, _ a1: Vec2, to p0: Vec2, _ p1: Vec2, cross: Double, flip: Bool) -> Affine2? {
        let sl = Geometry.dist(a0, a1)
        let ll = Geometry.dist(p0, p1)
        guard sl > 1e-9, ll > 1e-9 else { return nil }
        let us = Vec2((a1.x - a0.x) / sl, (a1.y - a0.y) / sl)
        let vs = Vec2(-us.y, us.x)
        let ul = Vec2((p1.x - p0.x) / ll, (p1.y - p0.y) / ll)
        let sign = flip ? -1.0 : 1.0
        let vl = Vec2(-ul.y * sign, ul.x * sign)
        let along = ll / sl
        // L = along·(ul ⊗ us) + cross·(vl ⊗ vs)
        let la = along * ul.x * us.x + cross * vl.x * vs.x
        let lc = along * ul.x * us.y + cross * vl.x * vs.y
        let lb = along * ul.y * us.x + cross * vl.y * vs.x
        let ld = along * ul.y * us.y + cross * vl.y * vs.y
        let tx = p0.x - (la * a0.x + lc * a0.y)
        let ty = p0.y - (lb * a0.x + ld * a0.y)
        return Affine2(a: la, b: lb, c: lc, d: ld, tx: tx, ty: ty)
    }

    /// `bone` with the mirror side chosen so the result is (or is not) a reflection.
    public static func bone(from a0: Vec2, _ a1: Vec2, to p0: Vec2, _ p1: Vec2, cross: Double, reflected: Bool) -> Affine2? {
        guard let m = bone(from: a0, a1, to: p0, p1, cross: cross, flip: false) else { return nil }
        if (m.determinant < 0) == reflected { return m }
        return bone(from: a0, a1, to: p0, p1, cross: cross, flip: true)
    }

    /// `bone` with the mirror side chosen so the picture's "down" stays down on screen.
    public static func boneUpright(from a0: Vec2, _ a1: Vec2, to p0: Vec2, _ p1: Vec2, cross: Double) -> Affine2? {
        guard let m = bone(from: a0, a1, to: p0, p1, cross: cross, flip: false) else { return nil }
        if m.applyLinear(Vec2(0, 1)).y >= 0 { return m }
        return bone(from: a0, a1, to: p0, p1, cross: cross, flip: true)
    }
}

/// The bone pictures and where each joint sits on them. Pictures are rendered from the
/// BodyParts3D anatomy models (CC BY 4.0) by `tools/xray/build_assets.py`.
public struct XRayAtlas: Decodable, Sendable {
    public struct Sprite: Decodable, Sendable {
        public var file: String
        public var size: [Double]
        public var ppm: Double
        public var anchors: [String: [Double]]
        public var yaw: Double?

        public func anchor(_ name: String) -> Vec2? {
            guard let p = anchors[name], p.count >= 2 else { return nil }
            return Vec2(p[0], p[1])
        }
    }

    public var attribution: String
    public var sprites: [String: Sprite]
    public var joints: [String: [Double]]

    public func joint(_ name: String) -> Vec2? {
        guard let p = joints[name], p.count >= 2 else { return nil }
        return Vec2(p[0], p[1])
    }

    /// Distance between two joints of the model, in metres (front view).
    public func modelDistance(_ a: String, _ b: String) -> Double {
        guard let p = joint(a), let q = joint(b) else { return 1 }
        return max(1e-6, Geometry.dist(p, q))
    }

    public static func load(from directory: URL) throws -> XRayAtlas {
        let data = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        return try JSONDecoder().decode(XRayAtlas.self, from: data)
    }

    /// The copy bundled with the app.
    public static func bundledDirectory() -> URL? {
        Bundle.main.url(forResource: "XRay", withExtension: nil)
    }
}

/// Where the body is in the picture, in view points (top-left origin).
/// Keys: eye_L, eye_R, mouth, nose, shoulder_L/R, elbow_L/R, wrist_L/R,
/// hip_L/R, knee_L/R, ankle_L/R ("L" is the person's own left).
public struct BodyLandmarks: Equatable, Sendable {
    public var points: [String: Vec2]
    /// How visible each point is, 0…1 (fades bones in and out). Missing means 1.
    public var presence: [String: Double]
    /// Each hand's 21 joints, same order as `JointIndex`.
    public var hands: [[Vec2]]
    public var handPresence: [Double]

    public init(points: [String: Vec2] = [:], presence: [String: Double] = [:], hands: [[Vec2]] = [], handPresence: [Double] = []) {
        self.points = points
        self.presence = presence
        self.hands = hands
        self.handPresence = handPresence
    }

    func alpha(_ keys: String...) -> Double {
        keys.map { presence[$0] ?? 1 }.min() ?? 1
    }
}

/// One bone picture placed on screen.
public struct BonePlacement: Equatable, Sendable {
    public var sprite: String
    /// Sprite pixels (top-left origin) → view points (top-left origin).
    public var transform: Affine2
    public var opacity: Double
}

/// Fits the bone pictures onto tracked face, body and hand points.
public enum SkeletonRig {
    public static let fingerChains: [(String, [JointIndex])] = [
        ("thumb", [.thumbCMC, .thumbMP, .thumbIP, .thumbTip]),
        ("index", [.indexMCP, .indexPIP, .indexDIP, .indexTip]),
        ("middle", [.middleMCP, .middlePIP, .middleDIP, .middleTip]),
        ("ring", [.ringMCP, .ringPIP, .ringDIP, .ringTip]),
        ("little", [.littleMCP, .littlePIP, .littleDIP, .littleTip]),
    ]

    public static func place(
        _ body: BodyLandmarks,
        atlas: XRayAtlas,
        viewSize: Vec2,
        previewMirrored: Bool
    ) -> [BonePlacement] {
        var out: [BonePlacement] = []
        var p = body.points
        func sprite(_ k: String) -> XRayAtlas.Sprite? { atlas.sprites[k] }

        // Is the picture a mirror image of the model's front view? (The model's own
        // left is on the picture's right, like a camera that isn't mirrored.)
        let reflected: Bool
        if let l = p["shoulder_L"], let r = p["shoulder_R"] {
            reflected = l.x < r.x
        } else if let l = p["eye_L"], let r = p["eye_R"] {
            reflected = l.x < r.x
        } else {
            reflected = previewMirrored
        }

        // Pixels per metre of the real body.
        var bodyScale: Double?
        if let l = p["shoulder_L"], let r = p["shoulder_R"] {
            bodyScale = Geometry.dist(l, r) / atlas.modelDistance("shoulder_L", "shoulder_R")
        } else if let l = p["eye_L"], let r = p["eye_R"] {
            bodyScale = Geometry.dist(l, r) / atlas.modelDistance("eye_L", "eye_R")
        }

        // Rib cage and spine.
        var thorax: Affine2?
        if let scale = bodyScale, let l = p["shoulder_L"], let r = p["shoulder_R"], let s = sprite("thorax"),
           let a0 = s.anchor("shoulder_L"), let a1 = s.anchor("shoulder_R"),
           let m = Affine2.boneUpright(from: a0, a1, to: l, r, cross: scale / s.ppm) {
            thorax = m
            out.append(BonePlacement(sprite: "thorax", transform: m, opacity: body.alpha("shoulder_L", "shoulder_R")))
        }
        if let scale = bodyScale, let l = p["hip_L"], let r = p["hip_R"], let s = sprite("pelvis"),
           let a0 = s.anchor("hip_L"), let a1 = s.anchor("hip_R"),
           let m = Affine2.boneUpright(from: a0, a1, to: l, r, cross: scale / s.ppm) {
            out.append(BonePlacement(sprite: "pelvis", transform: m, opacity: body.alpha("hip_L", "hip_R")))
        }

        // Skull: fit eyes and mouth, then pick the turn of the head whose nose lands closest.
        if let el = p["eye_L"], let er = p["eye_R"], let mo = p["mouth"] {
            var best: (Double, String, Affine2)?
            for (key, s) in atlas.sprites where key.hasPrefix("skull_") {
                guard let a = s.anchor("eye_L"), let b = s.anchor("eye_R"), let c = s.anchor("mouth"),
                      let m = Affine2.fromTriangles([a, b, c], [el, er, mo]) else { continue }
                let err: Double
                if let nose = p["nose"], let n = s.anchor("nose") {
                    err = Geometry.dist(m.apply(n), nose) + abs(s.yaw ?? 0) * 1e-4
                } else {
                    err = abs(s.yaw ?? 0)
                }
                if best == nil || err < best!.0 { best = (err, key, m) }
            }
            if let best {
                let key = best.1, skull = best.2
                let faceAlpha = body.alpha("eye_L", "eye_R", "mouth")
                // Neck: from the skull's base to the top of the rib cage.
                if let thorax, let scale = bodyScale, let s = sprite("neck"),
                   let na = s.anchor("atlas"), let nb = s.anchor("c7"),
                   let sa = sprite(key)?.anchor("atlas"), let tc = sprite("thorax")?.anchor("c7"),
                   let m = Affine2.bone(from: na, nb, to: skull.apply(sa), thorax.apply(tc), cross: scale / s.ppm, reflected: reflected) {
                    out.append(BonePlacement(sprite: "neck", transform: m, opacity: min(faceAlpha, body.alpha("shoulder_L", "shoulder_R"))))
                }
                out.append(BonePlacement(sprite: key, transform: skull, opacity: faceAlpha))
            }
        }

        // Upper arm hanging out of the picture: if the shoulder is in view but the elbow
        // isn't, and the elbow would fall outside the picture, point the arm down the body.
        if let thorax, let scale = bodyScale {
            var down = thorax.applyLinear(Vec2(0, 1))
            let len = max(1e-9, hypot(down.x, down.y))
            down = Vec2(down.x / len, down.y / len)
            for side in ["L", "R"] {
                guard let sh = p["shoulder_\(side)"], p["elbow_\(side)"] == nil else { continue }
                let guess = sh + down * (atlas.modelDistance("shoulder_\(side)", "elbow_\(side)") * scale)
                if guess.x < 0 || guess.y < 0 || guess.x > viewSize.x || guess.y > viewSize.y {
                    p["elbow_\(side)"] = guess
                }
            }
        }

        // Arms and legs.
        let limbs: [(String, String, String)] = [
            ("humerus", "shoulder", "elbow"), ("forearm", "elbow", "wrist"),
            ("femur", "hip", "knee"), ("shin", "knee", "ankle"),
        ]
        if let scale = bodyScale {
            for side in ["L", "R"] {
                for (seg, j0, j1) in limbs {
                    let k = "\(seg)_\(side)", a = "\(j0)_\(side)", b = "\(j1)_\(side)"
                    guard let p0 = p[a], let p1 = p[b], let s = sprite(k),
                          let s0 = s.anchor(a), let s1 = s.anchor(b),
                          let m = Affine2.bone(from: s0, s1, to: p0, p1, cross: scale / s.ppm, reflected: reflected) else { continue }
                    out.append(BonePlacement(sprite: k, transform: m, opacity: min(body.presence[a] ?? 1, body.presence[b] ?? 1)))
                }
            }
        }

        // Hands: the palm is fitted to wrist, index and little knuckles; each finger
        // bone then stretches between its two joints.
        for (i, h) in body.hands.enumerated() where h.count == 21 {
            let alpha = i < body.handPresence.count ? body.handPresence[i] : 1
            guard let s = sprite("palm"), let w = s.anchor("hand_wrist"), let ix = s.anchor("index_mcp"),
                  let lt = s.anchor("little_mcp"),
                  let palm = Affine2.fromTriangles([w, ix, lt], [h[0], h[JointIndex.indexMCP.rawValue], h[JointIndex.littleMCP.rawValue]])
            else { continue }
            out.append(BonePlacement(sprite: "palm", transform: palm, opacity: alpha))
            let handScale = Geometry.dist(h[0], h[JointIndex.middleMCP.rawValue]) / atlas.modelDistance("hand_wrist", "middle_mcp")
            let handReflected = palm.determinant < 0
            for (finger, chain) in fingerChains {
                let names: [(String, String, String)] = finger == "thumb"
                    ? [("thumb_1", "thumb_cmc", "thumb_mp"), ("thumb_p", "thumb_mp", "thumb_ip"), ("thumb_d", "thumb_ip", "thumb_tip")]
                    : [("\(finger)_p", "\(finger)_mcp", "\(finger)_pip"), ("\(finger)_m", "\(finger)_pip", "\(finger)_dip"), ("\(finger)_d", "\(finger)_dip", "\(finger)_tip")]
                for (n, (k, a, b)) in names.enumerated() {
                    guard let s = sprite(k), let s0 = s.anchor(a), let s1 = s.anchor(b),
                          let m = Affine2.bone(from: s0, s1, to: h[chain[n].rawValue], h[chain[n + 1].rawValue],
                                               cross: handScale / s.ppm, reflected: handReflected) else { continue }
                    out.append(BonePlacement(sprite: k, transform: m, opacity: alpha))
                }
            }
        }
        return out
    }
}
