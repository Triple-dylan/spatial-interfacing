import SwiftUI

/// Bone shapes gathered for one frame, then drawn as a hologram: bright cyan
/// outlines with a faint fill, over a blurred glow, screened onto the scanner view.
struct BoneInk {
    enum Fill {
        case plain(Double)
        case radial(center: CGPoint, inner: CGFloat, outer: CGFloat, stops: [(Double, Double)])
    }

    struct Item {
        var path: Path
        var fill: Fill?
        var evenOdd = false
        var stroke: Double = 0
        var lineWidth: CGFloat = 1
        var roundCap = false
        var clip: Path?
        /// Fade of the face or body this bone belongs to.
        var opacity: Double = 1
    }

    var items: [Item] = []
    /// Applied to every item added from now on (set per face or body for fading).
    var opacity: Double = 1

    mutating func add(_ path: Path, fill: Double? = nil, stroke: Double = 0, width: CGFloat = 1) {
        append(Item(path: path, fill: fill.map { .plain($0) }, stroke: stroke, lineWidth: width))
    }

    mutating func append(_ item: Item) {
        var it = item
        it.opacity = opacity
        items.append(it)
    }
}

enum XRayBoneRenderer {
    static let boneColor = Color(red: 0.78, green: 1.0, blue: 1.0)
    static let edgeColor = Color(red: 0.78, green: 1.0, blue: 1.0)
    static let glowColor = Color(red: 0.2, green: 0.75, blue: 0.85)
    /// Hologram look: faint fills, strong outlines.
    static let fillScale = 0.22
    static let strokeScale = 1.35

    static func strokeAlpha(_ item: BoneInk.Item) -> Double {
        // Wide tube strokes (ribs, collarbones) stay softer so they read as glowing bone, not bars.
        min(item.roundCap && item.lineWidth > 4 ? 0.6 : 1.0, item.stroke * strokeScale) * item.opacity
    }

    // MARK: Drawing

    static func render(_ ink: BoneInk, in context: GraphicsContext, glowRadius: CGFloat = 9) {
        var ctx = context
        ctx.blendMode = .screen
        ctx.drawLayer { glow in
            glow.addFilter(.blur(radius: glowRadius))
            for item in ink.items {
                if let fill = item.fill {
                    glow.fill(item.path, with: .color(glowColor.opacity(alpha(fill) * fillScale * 1.5 * item.opacity)),
                              style: FillStyle(eoFill: item.evenOdd))
                }
                if item.stroke > 0 {
                    glow.stroke(item.path, with: .color(glowColor.opacity(strokeAlpha(item) * 0.9)),
                                style: StrokeStyle(lineWidth: item.lineWidth * 3, lineCap: item.roundCap ? .round : .butt, lineJoin: .round))
                }
            }
        }
        ctx.drawLayer { layer in
            for item in ink.items {
                if let clip = item.clip {
                    layer.drawLayer { clipped in
                        clipped.clip(to: clip)
                        draw(item, in: &clipped)
                    }
                } else {
                    draw(item, in: &layer)
                }
            }
        }
    }

    private static func alpha(_ fill: BoneInk.Fill) -> Double {
        switch fill {
        case .plain(let a): return a
        case .radial(_, _, _, let stops): return stops.map(\.1).max() ?? 0.2
        }
    }

    private static func draw(_ item: BoneInk.Item, in layer: inout GraphicsContext) {
        if let fill = item.fill {
            let style = FillStyle(eoFill: item.evenOdd)
            let k = fillScale * item.opacity
            switch fill {
            case .plain(let a):
                layer.fill(item.path, with: .color(boneColor.opacity(a * k)), style: style)
            case let .radial(center, inner, outer, stops):
                let gradient = Gradient(stops: stops.map { Gradient.Stop(color: boneColor.opacity($0.1 * k), location: $0.0) })
                layer.fill(item.path, with: .radialGradient(gradient, center: center, startRadius: inner, endRadius: outer), style: style)
            }
        }
        if item.stroke > 0 {
            layer.stroke(item.path, with: .color(edgeColor.opacity(strokeAlpha(item))),
                         style: StrokeStyle(lineWidth: item.lineWidth, lineCap: item.roundCap ? .round : .butt, lineJoin: .round))
        }
    }

    // MARK: Paths

    static func spline(_ pts: [Vec2], closed: Bool = true, tension: Double = 0.5) -> Path {
        var path = Path()
        addSpline(pts, to: &path, closed: closed, tension: tension)
        return path
    }

    static func addSpline(_ pts: [Vec2], to path: inout Path, closed: Bool = true, tension: Double = 0.5) {
        let segments = Spline.catmullRom(pts, closed: closed, tension: tension)
        guard let first = segments.first else { return }
        path.move(to: first.start.cgPoint)
        for s in segments {
            path.addCurve(to: s.end.cgPoint, control1: s.control1.cgPoint, control2: s.control2.cgPoint)
        }
        if closed { path.closeSubpath() }
    }

    // MARK: Whole frame

    /// Everything the X-ray shows: skulls, bodies, hands.
    static func ink(for frame: AnatomyFrame, hands: [[Vec2]]) -> BoneInk {
        var ink = BoneInk()
        var skullBases: [(Vec2, Double, Double)] = []
        for body in frame.bodies {
            ink.opacity = body.opacity
            addBody(body, to: &ink)
        }
        for face in frame.faces {
            ink.opacity = face.opacity
            if let base = addSkull(face, to: &ink) { skullBases.append((base.0, base.1, face.opacity)) }
        }
        // Neck bones from under each skull down to the nearest body's neck.
        for (base, iod, fade) in skullBases {
            ink.opacity = fade
            let neck = frame.bodies.compactMap { neckPoint($0) }
                .min(by: { Geometry.dist($0, base) < Geometry.dist($1, base) })
            let bottom = neck.flatMap { Geometry.dist($0, base) < iod * 4.5 ? $0 : nil } ?? (base + Vec2(0, iod * 1.1))
            addCervical(top: base, bottom: bottom, width: iod * 0.5, to: &ink)
        }
        let bodyWrists = frame.bodies.flatMap { b in [b[.leftWrist], b[.rightWrist]].compactMap { $0 } }
        for joints in hands where joints.count == 21 {
            let palm = Geometry.dist(joints[0], joints[9])
            let armShown = bodyWrists.contains { Geometry.dist($0, joints[0]) < palm * 0.9 }
            ink.opacity = 1
            addHand(joints, forearm: !armShown, to: &ink)
        }
        return ink
    }

    private static func neckPoint(_ body: BodyAnatomy) -> Vec2? {
        if let l = body[.leftShoulder], let r = body[.rightShoulder] {
            let mid = Geometry.midpoint(l, r)
            return mid - Vec2(0, Geometry.dist(l, r) * 0.025)
        }
        return body[.neck]
    }

    // MARK: Skull

    /// Adds the skull; returns where the neck starts and the eye distance.
    @discardableResult
    static func addSkull(_ face: FaceAnatomy, to ink: inout BoneInk) -> (Vec2, Double)? {
        guard let m = BoneShapes.skullFrame(face) else { return nil }
        let iod = face.eyeDistance
        guard iod > 6 else { return nil }
        let lw = CGFloat(max(1.2, iod * 0.022))
        func T(_ p: [Vec2]) -> [Vec2] { p.map(m.apply) }

        let cranium = T(BoneShapes.fullLoop(BoneShapes.craniumRight))
        var skull = Path()
        addSpline(cranium, to: &skull)
        addSpline(T(BoneShapes.orbitRight), to: &skull)
        addSpline(T(BoneShapes.mirrored(BoneShapes.orbitRight)), to: &skull)
        addSpline(T(BoneShapes.fullLoop(BoneShapes.nasalRight)), to: &skull)
        let c = m.apply(Vec2(0, -0.3)).cgPoint
        let r = CGFloat(iod * 1.9)
        ink.append(.init(
            path: skull,
            fill: .radial(center: c, inner: r * 0.1, outer: r, stops: [(0, 0.10), (0.7, 0.2), (1, 0.34)]),
            evenOdd: true, stroke: 0.6, lineWidth: lw * 1.1
        ))
        // Skull vault seen edge-on: a bright band just inside the outline.
        let vault = spline(cranium)
        ink.append(.init(path: vault, stroke: 0.32, lineWidth: CGFloat(iod * 0.14), clip: vault))
        ink.append(.init(path: vault, stroke: 0.25, lineWidth: CGFloat(iod * 0.05), clip: vault))
        for orbit in [BoneShapes.orbitRight, BoneShapes.mirrored(BoneShapes.orbitRight)] {
            ink.add(spline(T(orbit)), stroke: 0.5, width: lw * 2.2)
        }
        for z in [BoneShapes.zygomaRight, BoneShapes.mirrored(BoneShapes.zygomaRight)] {
            ink.add(spline(T(z)), fill: 0.22, stroke: 0.4, width: lw)
        }
        ink.add(spline(T(BoneShapes.nasalBone)), fill: 0.25, stroke: 0.5, width: lw)
        ink.add(spline(T(BoneShapes.suture), closed: false), stroke: 0.28, width: lw)
        ink.add(spline(T(BoneShapes.mandible)), fill: 0.22, stroke: 0.6, width: lw * 1.2)
        for side in [1.0, -1.0] {
            for (upper, set) in [(true, BoneShapes.upperTeeth), (false, BoneShapes.lowerTeeth)] {
                for t in set {
                    let tooth = BoneShapes.tooth(centerX: t.0 * side, width: t.1, crown: t.2, root: t.3, upper: upper)
                    ink.add(spline(T(tooth.crown)), fill: 0.5, stroke: 0.7, width: lw * 0.5)
                }
            }
        }
        return (m.apply(Vec2(0, 1.45)), iod)
    }

    static func addCervical(top: Vec2, bottom: Vec2, width: Double, to ink: inout BoneInk) {
        let n = 7
        for i in 0..<n {
            let t0 = Double(i) / Double(n)
            let t1 = (Double(i) + 0.86) / Double(n)
            let a = top + (bottom - top) * t0
            let b = top + (bottom - top) * t1
            let pts = BoneShapes.vertebra(top: a, bottom: b, width: width * (0.85 + 0.15 * t0))
            guard !pts.isEmpty else { continue }
            ink.add(spline(pts, tension: 0.35), fill: 0.3, stroke: 0.6, width: 1.5)
        }
    }

    // MARK: Body

    static func addBody(_ body: BodyAnatomy, to ink: inout BoneInk) {
        if var ls = body[.leftShoulder], var rs = body[.rightShoulder] {
            if ls.x > rs.x { swap(&ls, &rs) }
            addTorso(ls: ls, rs: rs, body: body, to: &ink)
        }
        if var lh = body[.leftHip], var rh = body[.rightHip] {
            if lh.x > rh.x { swap(&lh, &rh) }
            addPelvisAndLegs(lh: lh, rh: rh, body: body, to: &ink)
        }
    }

    private static func addTorso(ls: Vec2, rs: Vec2, body: BodyAnatomy, to ink: inout BoneInk) {
        let mid = Geometry.midpoint(ls, rs)
        let ex = rs - mid
        let h = Geometry.dist(ls, rs) / 2
        guard h > 8 else { return }
        var ey = Vec2(-ex.y, ex.x)
        if ey.y < 0 { ey = ey * -1 }
        var hasRoot = false
        if let root = body[.root], Geometry.dist(root, mid) > h * 1.2 {
            ey = (root - mid) * (1 / 2.6)
            hasRoot = true
        }
        let f = Affine2.frame(origin: mid, ex: ex, ey: ey)
        func T(_ raw: [(Double, Double)]) -> [Vec2] { raw.map { f.apply(Vec2($0.0, $0.1)) } }
        let lw = CGFloat(max(1.2, h * 0.012))

        for s in [1.0, -1.0] {  // shoulder blades, behind and faint
            ink.add(spline(T([(0.98 * s, -0.02), (0.55 * s, 0.02), (0.48 * s, 0.2), (0.62 * s, 0.78), (0.88 * s, 0.3)])),
                    fill: 0.08, stroke: 0.16, width: lw)
        }
        for i in 0..<12 {  // chest spine
            let y = 0.08 + Double(i) * 0.115
            let w = 0.17 + Double(i) * 0.006
            ink.add(spline(T([(-w / 2, y), (w / 2, y), (w / 2 * 1.08, y + 0.085), (-w / 2 * 1.08, y + 0.085)]), tension: 0.3),
                    fill: 0.2, stroke: 0.35, width: lw)
        }
        if hasRoot {  // lower back
            for i in 0..<5 {
                let y = 1.5 + Double(i) * 0.21
                let w = 0.24 + Double(i) * 0.01
                ink.add(spline(T([(-w / 2, y), (w / 2, y), (w * 0.62, y + 0.08), (w / 2, y + 0.17), (-w / 2, y + 0.17), (-w * 0.62, y + 0.08)]), tension: 0.3),
                        fill: 0.22, stroke: 0.4, width: lw)
            }
        }
        for i in 0..<10 {  // ribs
            let di = Double(i)
            let y = 0.16 + di * 0.115
            let wout = min(0.5 + di * 0.06, 0.86)
            for s in [1.0, -1.0] {
                let pts = T([(0.07 * s, y), (0.35 * s, y - 0.07), (wout * s, y + 0.02), (wout * 1.02 * s, y + 0.2),
                             (wout * 0.8 * s, y + 0.36 + di * 0.01), (0.28 * s * (1 + di * 0.08), y + 0.46 + di * 0.02)])
                var item = BoneInk.Item(path: spline(pts, closed: false), stroke: 0.32, lineWidth: CGFloat(h * 0.032))
                item.roundCap = true
                ink.append(item)
            }
        }
        ink.add(spline(T([(-0.09, 0.14), (0.09, 0.14), (0.1, 0.36), (0.06, 0.42), (0.07, 1.05), (0, 1.16), (-0.07, 1.05), (-0.06, 0.42), (-0.1, 0.36)]), tension: 0.3),
                fill: 0.18, stroke: 0.4, width: lw)
        for s in [1.0, -1.0] {  // collarbones
            let path = spline(T([(0.09 * s, 0.12), (0.35 * s, 0.05), (0.62 * s, 0.06), (0.9 * s, -0.04)]), closed: false)
            var thick = BoneInk.Item(path: path, stroke: 0.42, lineWidth: CGFloat(h * 0.06))
            thick.roundCap = true
            ink.append(thick)
            var core = BoneInk.Item(path: path, stroke: 0.3, lineWidth: CGFloat(h * 0.02))
            core.roundCap = true
            ink.append(core)
        }
        // Arms: follow the real elbows and wrists when Vision sees them.
        for (s, shoulderJ, elbowJ, wristJ) in [(1.0, BodyJoint.rightShoulder, BodyJoint.rightElbow, BodyJoint.rightWrist),
                                              (-1.0, BodyJoint.leftShoulder, BodyJoint.leftElbow, BodyJoint.leftWrist)] {
            let shoulder = s > 0 ? rs : ls
            _ = shoulderJ
            let start = f.apply(Vec2(1.0 * s, 0.12))
            let elbowPoint = body[elbowJ].flatMap { Geometry.dist($0, shoulder) > h * 0.4 ? $0 : nil }
            let elbow = elbowPoint ?? f.apply(Vec2(1.08 * s, 1.5))
            let humerus = BoneShapes.longBone(from: start, to: elbow, width: h * 0.12, knob: 1.9)
            if !humerus.isEmpty { ink.add(spline(humerus), fill: 0.24, stroke: 0.55, width: lw * 1.2) }
            let head = BoneShapes.ellipse(center: f.apply(Vec2(0.98 * s, 0.1)), axis: ex, rx: h * 0.14, ry: h * 0.14)
            ink.add(spline(head), fill: 0.18, stroke: 0.5, width: lw * 1.2)
            if let e = elbowPoint, let w = body[wristJ], Geometry.dist(e, w) > h * 0.3 {
                addForearm(elbow: e, wrist: w, width: h * 0.08, lw: lw, to: &ink)
            }
        }
    }

    static func addForearm(elbow: Vec2, wrist: Vec2, width: Double, lw: CGFloat, to ink: inout BoneInk) {
        let len = Geometry.dist(elbow, wrist)
        guard len > 1 else { return }
        let u = (wrist - elbow) * (1 / len)
        let n = Vec2(-u.y, u.x)
        let radius = BoneShapes.longBone(from: elbow + n * (width * 0.55), to: wrist + n * (width * 0.75), width: width, knob: 1.55)
        let ulna = BoneShapes.longBone(from: elbow - n * (width * 0.5), to: wrist - n * (width * 0.6), width: width * 0.8, knob: 1.45)
        if !radius.isEmpty { ink.add(spline(radius), fill: 0.2, stroke: 0.5, width: lw) }
        if !ulna.isEmpty { ink.add(spline(ulna), fill: 0.2, stroke: 0.5, width: lw) }
    }

    private static func addPelvisAndLegs(lh: Vec2, rh: Vec2, body: BodyAnatomy, to ink: inout BoneInk) {
        let mid = Geometry.midpoint(lh, rh)
        let ex = rh - mid
        let u = Geometry.dist(lh, rh) / 2
        guard u > 6 else { return }
        var ey = Vec2(-ex.y, ex.x)
        if ey.y < 0 { ey = ey * -1 }
        let f = Affine2.frame(origin: mid, ex: ex, ey: ey)
        func T(_ raw: [(Double, Double)]) -> [Vec2] { raw.map { f.apply(Vec2($0.0, $0.1)) } }
        let lw = CGFloat(max(1.2, u * 0.02))

        let ilium: [(Double, Double)] = [(0.3, -0.95), (0.85, -1.38), (1.5, -1.32), (1.85, -0.92), (1.62, -0.45), (1.28, -0.2),
                                         (1.2, 0.12), (1.05, 0.62), (0.62, 0.82), (0.12, 0.62), (0.12, 0.4), (0.55, 0.28),
                                         (0.72, -0.05), (0.42, -0.5)]
        for s in [1.0, -1.0] {
            var hip = Path()
            addSpline(T(ilium.map { ($0.0 * s, $0.1) }), to: &hip)
            addSpline(BoneShapes.ellipse(center: f.apply(Vec2(0.62 * s, 0.52)), axis: ex, rx: u * 0.22, ry: u * 0.15), to: &hip)
            ink.append(.init(path: hip, fill: .plain(0.2), evenOdd: true, stroke: 0.5, lineWidth: lw))
        }
        ink.add(spline(T([(-0.42, -1.0), (0.42, -1.0), (0.3, -0.3), (0.12, 0.15), (0, 0.22), (-0.12, 0.15), (-0.3, -0.3)])),
                fill: 0.22, stroke: 0.45, width: lw)

        for (s, hipJ, kneeJ, ankleJ) in [(1.0, BodyJoint.rightHip, BodyJoint.rightKnee, BodyJoint.rightAnkle),
                                         (-1.0, BodyJoint.leftHip, BodyJoint.leftKnee, BodyJoint.leftAnkle)] {
            _ = hipJ
            let hip = s > 0 ? rh : lh
            ink.add(spline(BoneShapes.ellipse(center: hip, axis: ex, rx: u * 0.3, ry: u * 0.3)), fill: 0.2, stroke: 0.55, width: lw)
            let neckEnd = f.apply(Vec2(1.38 * s, 0.32))
            let neck = BoneShapes.longBone(from: hip, to: neckEnd, width: u * 0.26, knob: 1.3)
            if !neck.isEmpty { ink.add(spline(neck), fill: 0.18, stroke: 0.4, width: lw) }
            guard let knee = body[kneeJ], Geometry.dist(knee, hip) > u * 0.8 else { continue }
            let femur = BoneShapes.longBone(from: neckEnd, to: knee, width: u * 0.32, knob: 1.65)
            if !femur.isEmpty { ink.add(spline(femur), fill: 0.24, stroke: 0.55, width: lw * 1.2) }
            ink.add(spline(BoneShapes.ellipse(center: knee, axis: knee - hip, rx: u * 0.2, ry: u * 0.17)), fill: 0.22, stroke: 0.45, width: lw)
            guard let ankle = body[ankleJ], Geometry.dist(ankle, knee) > u * 0.8 else { continue }
            let legLen = Geometry.dist(knee, ankle)
            let dir = (ankle - knee) * (1 / legLen)
            var out = Vec2(-dir.y, dir.x)
            if (out.x > 0) != (s > 0) { out = out * -1 }  // fibula sits on the outside
            let tibia = BoneShapes.longBone(from: knee, to: ankle, width: u * 0.3, knob: 1.7)
            if !tibia.isEmpty { ink.add(spline(tibia), fill: 0.24, stroke: 0.55, width: lw * 1.2) }
            let fibula = BoneShapes.longBone(from: knee + out * (u * 0.24) + dir * (u * 0.15), to: ankle + out * (u * 0.2),
                                             width: u * 0.12, knob: 1.5)
            if !fibula.isEmpty { ink.add(spline(fibula), fill: 0.18, stroke: 0.45, width: lw) }
            // Foot: ankle bones, then five bones fanning out toward the toes.
            let heel = ankle + dir * (legLen * 0.06)
            ink.add(spline(BoneShapes.ellipse(center: heel, axis: dir, rx: u * 0.2, ry: u * 0.16)), fill: 0.22, stroke: 0.45, width: lw)
            for k in -2...2 {
                let side = out * (Double(k) * u * 0.09)
                let base = heel + dir * (u * 0.22) + side
                let tip = base + (dir + out * (Double(k) * 0.12)) * (legLen * 0.2)
                let bone = BoneShapes.longBone(from: base, to: tip, width: u * 0.08, knob: 1.5)
                if !bone.isEmpty { ink.add(spline(bone), fill: 0.2, stroke: 0.45, width: lw * 0.8) }
            }
        }
    }

    // MARK: Hand

    static func addHand(_ j: [Vec2], forearm: Bool, to ink: inout BoneInk) {
        let wrist = j[0]
        let palm = Geometry.dist(wrist, j[9])
        guard palm > 8 else { return }
        let u = (j[9] - wrist) * (1 / palm)
        var n = Vec2(-u.y, u.x)
        let toThumb = j[1] - wrist
        if toThumb.x * n.x + toThumb.y * n.y < 0 { n = n * -1 }
        func W(_ t: Double, _ s: Double) -> Vec2 { wrist + u * (t * palm) + n * (s * palm) }
        let lw = CGFloat(max(1.0, palm * 0.018))

        func bone(_ pts: [Vec2], _ fill: Double, _ stroke: Double, _ width: CGFloat) {
            guard !pts.isEmpty else { return }
            ink.add(spline(pts), fill: fill, stroke: stroke, width: width)
        }
        if forearm {
            bone(BoneShapes.longBone(from: W(-1.6, 0.11), to: W(-0.02, 0.14), width: palm * 0.13, knob: 1.55), 0.2, 0.5, lw)
            bone(BoneShapes.longBone(from: W(-1.6, -0.1), to: W(-0.03, -0.12), width: palm * 0.1, knob: 1.4), 0.2, 0.5, lw)
        }
        let carpals: [(Double, Double, Double, Double)] = [
            (0.07, 0.15, 0.07, 0.05), (0.06, 0.03, 0.06, 0.045), (0.065, -0.08, 0.05, 0.045), (0.1, -0.17, 0.035, 0.035),
            (0.19, 0.19, 0.055, 0.045), (0.19, 0.08, 0.045, 0.05), (0.2, -0.02, 0.055, 0.06), (0.18, -0.13, 0.055, 0.05),
        ]
        for c in carpals {
            bone(BoneShapes.ellipse(center: W(c.0, c.1), axis: u, rx: c.3 * palm, ry: c.2 * palm, count: 10), 0.22, 0.5, lw * 0.8)
        }
        let fingers = [[1, 2, 3, 4], [5, 6, 7, 8], [9, 10, 11, 12], [13, 14, 15, 16], [17, 18, 19, 20]]
        let widths = [0.12, 0.1, 0.1, 0.092, 0.085]
        let bases = [W(0.2, 0.24), W(0.25, 0.12), W(0.26, 0.02), W(0.25, -0.08), W(0.23, -0.16)]
        for (f, idx) in fingers.enumerated() {
            let w = widths[f] * palm
            let chain = f == 0 ? idx.map { j[$0] } : [bases[f]] + idx.map { j[$0] }
            for k in 0..<(chain.count - 1) {
                let p = chain[k]
                let q = chain[k + 1]
                if k == chain.count - 2 {  // fingertip bone, tapered
                    bone(BoneShapes.longBone(from: p, to: p + (q - p) * 0.9, width: w * 0.75, knob: 1.35), 0.24, 0.6, lw)
                } else {
                    bone(BoneShapes.longBone(from: p, to: q, width: w * (k == 0 ? 1.0 : 0.88), knob: 1.5), 0.24, 0.6, lw)
                }
            }
        }
    }
}
