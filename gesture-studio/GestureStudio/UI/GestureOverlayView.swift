import SwiftUI

/// Overlay: pinch rings, four-dot clusters, strings, x-ray windows, trash. No skeletons outside x-ray.
struct GestureOverlayView: View {
    @EnvironmentObject private var controller: StudioController

    var body: some View {
        // Keep redrawing while an X-ray window is open so its scan line moves.
        TimelineView(.animation(paused: controller.windows.isEmpty && controller.draftWindow == nil)) { _ in
            canvas
        }
        .allowsHitTesting(false)
    }

    private var canvas: some View {
        Canvas { context, size in
            drawTrash(context: &context, size: size)
            for window in controller.windows {
                drawWindow(window, context: &context)
            }
            if let draft = controller.draftWindow {
                drawWindow(XRayWindowModel(id: -1, rect: draft.rect, state: "draft"), context: &context)
            }
            for string in controller.strings {
                drawString(string, context: &context)
            }
            if let draft = controller.draftString {
                drawDraftString(draft, note: controller.liveNote, context: &context)
            }
            for track in controller.tracks where track.missingMs == 0 {
                drawHandFeedback(track, context: &context)
            }
        }
        .allowsHitTesting(false)
    }

    private func drawTrash(context: inout GraphicsContext, size: CGSize) {
        let rect = Geometry.trashZoneRect(width: size.width, height: size.height)
        var path = Path(roundedRect: CGRect(x: rect.x, y: rect.y, width: rect.w, height: rect.h), cornerRadius: 12)
        let color = controller.trashHot ? Color.red.opacity(0.45) : Color.white.opacity(0.12)
        context.fill(path, with: .color(color))
        context.stroke(path, with: .color(.white.opacity(controller.trashHot ? 0.9 : 0.35)), lineWidth: 1.5)
        context.draw(
            Text("⌫").font(.system(size: 28)).foregroundColor(.white.opacity(0.8)),
            at: CGPoint(x: rect.center.x, y: rect.center.y)
        )
    }

    private func drawWindow(_ window: XRayWindowModel, context: inout GraphicsContext) {
        let r = CGRect(x: window.rect.x, y: window.rect.y, width: window.rect.w, height: window.rect.h)
        let shape = Path(roundedRect: r, cornerRadius: 6)
        let hasImage = controller.xrayImages[window.id] != nil
        let cyan = Color(red: 0.55, green: 0.98, blue: 1.0)

        context.drawLayer { layer in
            layer.clip(to: shape)
            if !hasImage {
                // No camera frame yet: dark plate so the bones still read as X-ray.
                layer.fill(shape, with: .color(Color(red: 0.0, green: 0.05, blue: 0.12).opacity(0.85)))
            }
            // Fine grid and a slow scan line sweeping down.
            var grid = Path()
            let step: CGFloat = 24
            var gx = r.minX + step
            while gx < r.maxX { grid.move(to: CGPoint(x: gx, y: r.minY)); grid.addLine(to: CGPoint(x: gx, y: r.maxY)); gx += step }
            var gy = r.minY + step
            while gy < r.maxY { grid.move(to: CGPoint(x: r.minX, y: gy)); grid.addLine(to: CGPoint(x: r.maxX, y: gy)); gy += step }
            layer.stroke(grid, with: .color(cyan.opacity(0.07)), lineWidth: 0.5)

            let phase = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.4) / 2.4
            let scanY = r.minY + r.height * phase
            let band = CGRect(x: r.minX, y: scanY - 18, width: r.width, height: 36)
            layer.fill(Path(band), with: .linearGradient(
                Gradient(colors: [cyan.opacity(0), cyan.opacity(0.22), cyan.opacity(0)]),
                startPoint: CGPoint(x: r.midX, y: band.minY),
                endPoint: CGPoint(x: r.midX, y: band.maxY)
            ))

            // Bones only inside the window.
            for track in controller.tracks where track.missingMs == 0 {
                drawBones(track, context: &layer)
            }
        }

        // Neon frame with corner brackets and a label.
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: 6))
            layer.stroke(shape, with: .color(cyan.opacity(0.8)), lineWidth: 5)
        }
        context.stroke(shape, with: .color(cyan), lineWidth: 1.5)
        let arm = min(28, min(r.width, r.height) * 0.25)
        var brackets = Path()
        for (corner, dx, dy) in [
            (CGPoint(x: r.minX, y: r.minY), 1.0, 1.0), (CGPoint(x: r.maxX, y: r.minY), -1.0, 1.0),
            (CGPoint(x: r.minX, y: r.maxY), 1.0, -1.0), (CGPoint(x: r.maxX, y: r.maxY), -1.0, -1.0),
        ] {
            brackets.move(to: CGPoint(x: corner.x + dx * arm, y: corner.y))
            brackets.addLine(to: corner)
            brackets.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * arm))
        }
        context.stroke(brackets, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        context.draw(
            Text("X-RAY").font(.system(size: 11, weight: .heavy, design: .monospaced)).foregroundColor(cyan),
            at: CGPoint(x: r.minX + 28, y: r.minY + 12)
        )
    }

    private static let bones: [(JointIndex, JointIndex)] = [
        (.wrist, .thumbCMC), (.thumbCMC, .thumbMP), (.thumbMP, .thumbIP), (.thumbIP, .thumbTip),
        (.wrist, .indexMCP), (.indexMCP, .indexPIP), (.indexPIP, .indexDIP), (.indexDIP, .indexTip),
        (.wrist, .middleMCP), (.middleMCP, .middlePIP), (.middlePIP, .middleDIP), (.middleDIP, .middleTip),
        (.wrist, .ringMCP), (.ringMCP, .ringPIP), (.ringPIP, .ringDIP), (.ringDIP, .ringTip),
        (.wrist, .littleMCP), (.littleMCP, .littlePIP), (.littlePIP, .littleDIP), (.littleDIP, .littleTip),
        (.indexMCP, .middleMCP), (.middleMCP, .ringMCP), (.ringMCP, .littleMCP),
    ]

    /// Glowing bones and joints, drawn into a layer already clipped to the window.
    private func drawBones(_ track: HandTrack, context: inout GraphicsContext) {
        var path = Path()
        for (a, b) in Self.bones {
            path.move(to: track.hand.joint(a).cgPoint)
            path.addLine(to: track.hand.joint(b).cgPoint)
        }
        let glow = Color(red: 0.6, green: 1.0, blue: 1.0)
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: 8))
            layer.stroke(path, with: .color(glow.opacity(0.9)), style: StrokeStyle(lineWidth: 12, lineCap: .round))
        }
        context.stroke(path, with: .color(.white.opacity(0.95)), style: StrokeStyle(lineWidth: 5, lineCap: .round))
        for j in track.hand.joints {
            let rr = CGRect(x: j.x - 4.5, y: j.y - 4.5, width: 9, height: 9)
            context.fill(Path(ellipseIn: rr), with: .color(.white))
            context.stroke(Path(ellipseIn: rr), with: .color(glow), lineWidth: 1.5)
        }
    }

    // MARK: - Neon strings

    /// Smooth path through the string's vibrating points.
    private func stringPath(_ points: [Vec2]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first.cgPoint)
        if points.count < 3 {
            for p in points.dropFirst() { path.addLine(to: p.cgPoint) }
            return path
        }
        for i in 1..<(points.count - 1) {
            let mid = Geometry.midpoint(points[i], points[i + 1])
            path.addQuadCurve(to: mid.cgPoint, control: points[i].cgPoint)
        }
        path.addLine(to: points[points.count - 1].cgPoint)
        return path
    }

    /// Glowing tube: wide soft halo, tighter glow, bright core.
    private func drawNeon(
        _ path: Path,
        hue: Double,
        intensity: Double,
        whiteness: Double,
        width: Double,
        context: inout GraphicsContext
    ) {
        let color = Color(hue: hue, saturation: 1, brightness: 1)
        let i = Geometry.clamp(intensity, 0, 1)
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: 10 + 10 * i))
            layer.stroke(path, with: .color(color.opacity(0.35 + 0.45 * i)),
                         style: StrokeStyle(lineWidth: width * 4, lineCap: .round, lineJoin: .round))
        }
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: 3))
            layer.stroke(path, with: .color(color.opacity(0.75 + 0.25 * i)),
                         style: StrokeStyle(lineWidth: width * 1.8, lineCap: .round, lineJoin: .round))
        }
        let core = Color(hue: hue, saturation: max(0, 0.55 - 0.55 * whiteness), brightness: 1)
        context.stroke(path, with: .color(core),
                       style: StrokeStyle(lineWidth: max(1.2, width * 0.7), lineCap: .round, lineJoin: .round))
    }

    private func drawString(_ string: HarpString, context: inout GraphicsContext) {
        let points = string.vibration.points(from: string.a, to: string.b)
        let path = stringPath(points)
        let hue = StringColor.hue(position: string.colorPosition)
        let motion = min(1, string.vibration.amplitude / 20)
        let intensity = 0.35 + (string.near ? 0.2 : 0) + 0.45 * max(string.flash, motion)
        drawNeon(
            path,
            hue: hue,
            intensity: intensity,
            whiteness: max(string.notePop, string.flash * 0.6),
            width: 2.6 + 2.0 * motion,
            context: &context
        )
        for end in [string.a, string.b] {
            let r = CGRect(x: end.x - 4, y: end.y - 4, width: 8, height: 8)
            context.fill(Path(ellipseIn: r), with: .color(Color(hue: hue, saturation: 0.7, brightness: 1)))
        }
        if !string.noteName.isEmpty {
            let mid = string.mid
            context.draw(
                Text(string.noteName)
                    .font(.system(size: 12 + 4 * string.notePop, weight: .bold, design: .rounded))
                    .foregroundColor(Color(hue: hue, saturation: 0.45, brightness: 1)),
                at: CGPoint(x: mid.x, y: mid.y - 18)
            )
        }
    }

    private func drawDraftString(_ draft: StringDraft, note: String, context: inout GraphicsContext) {
        var path = Path()
        path.move(to: draft.a.cgPoint)
        path.addLine(to: draft.b.cgPoint)
        // Color follows the length continuously while stretching.
        let size = controller.session.viewSize
        let position = StringColor.lengthPosition(
            lengthPx: Geometry.dist(draft.a, draft.b), viewWidth: size.x, viewHeight: size.y
        )
        let hue = StringColor.hue(position: position)
        drawNeon(path, hue: hue, intensity: 0.8, whiteness: 0.2, width: 2.4, context: &context)
        if !note.isEmpty {
            let mid = Geometry.midpoint(draft.a, draft.b)
            context.draw(
                Text(note).font(.system(size: 18, weight: .heavy, design: .rounded))
                    .foregroundColor(Color(hue: hue, saturation: 0.4, brightness: 1)),
                at: CGPoint(x: mid.x, y: mid.y - 22)
            )
        }
    }

    private func drawHandFeedback(_ track: HandTrack, context: inout GraphicsContext) {
        if controller.showDebugJoints {
            for j in track.hand.joints {
                let r = CGRect(x: j.x - 2, y: j.y - 2, width: 4, height: 4)
                context.fill(Path(ellipseIn: r), with: .color(.green.opacity(0.8)))
            }
        }

        if track.fourFingerPinching {
            let tips = [JointIndex.thumbTip, .indexTip, .middleTip, .ringTip]
            for tip in tips {
                let p = track.hand.rawJoint(tip)
                let r = CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)
                context.fill(Path(ellipseIn: r), with: .color(.cyan.opacity(0.95)))
            }
        }

        let pinch = track.hand.pinchPoint
        let radius: CGFloat = 12
        let ring = CGRect(x: pinch.x - radius, y: pinch.y - radius, width: radius * 2, height: radius * 2)
        context.stroke(Path(ellipseIn: ring), with: .color(.white.opacity(0.7)), lineWidth: 1.5)
        if track.pinchFill > 0.05 {
            let fillR = radius * track.pinchFill
            let filled = CGRect(x: pinch.x - fillR, y: pinch.y - fillR, width: fillR * 2, height: fillR * 2)
            context.fill(Path(ellipseIn: filled), with: .color(Color.orange.opacity(0.55 + 0.35 * track.pinchFill)))
        }
    }
}
