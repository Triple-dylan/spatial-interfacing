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
            // Skeleton for everyone the camera sees this moment; each X-ray box shows its part.
            let bones = (controller.windows.isEmpty && controller.draftWindow == nil)
                ? BoneInk()
                : XRayBoneRenderer.ink(for: controller.anatomy, hands: controller.tracks.map { $0.hand.joints })
            for window in controller.windows {
                drawWindow(window, bones: bones, context: &context)
            }
            if let draft = controller.draftWindow {
                drawWindow(XRayWindowModel(id: -1, rect: draft.rect, state: "draft"), bones: bones, context: &context)
            }
            for string in controller.strings {
                drawString(string, context: &context)
            }
            if let draft = controller.draftString {
                drawDraftString(draft, note: controller.liveNote, context: &context)
            }
            for track in controller.tracks {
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

    private func drawWindow(_ window: XRayWindowModel, bones: BoneInk, context: inout GraphicsContext) {
        let r = CGRect(x: window.rect.x, y: window.rect.y, width: window.rect.w, height: window.rect.h)
        let shape = Path(roundedRect: r, cornerRadius: 6)
        let hasImage = controller.xrayImages[window.id] != nil
        let cyan = Color(red: 0.55, green: 0.98, blue: 1.0)

        context.drawLayer { layer in
            layer.clip(to: shape)
            if !hasImage {
                // No camera frame yet: dark plate.
                layer.fill(shape, with: .color(Color(red: 0.0, green: 0.05, blue: 0.08).opacity(0.85)))
            }
            let t = Date().timeIntervalSinceReferenceDate
            // Dim the scanner picture a little so the skeleton stands out.
            if !bones.items.isEmpty {
                layer.fill(shape, with: .color(.black.opacity(0.25)))
            }
            // Faint HUD grid.
            var grid = Path()
            let step: CGFloat = 28
            var gx = r.minX + step
            while gx < r.maxX { grid.move(to: CGPoint(x: gx, y: r.minY)); grid.addLine(to: CGPoint(x: gx, y: r.maxY)); gx += step }
            var gy = r.minY + step
            while gy < r.maxY { grid.move(to: CGPoint(x: r.minX, y: gy)); grid.addLine(to: CGPoint(x: r.maxX, y: gy)); gy += step }
            layer.stroke(grid, with: .color(cyan.opacity(0.07)), lineWidth: 0.5)

            // Scan line sweeping down with a soft glowing trail behind it.
            let phase = t.truncatingRemainder(dividingBy: 2.2) / 2.2
            let scanY = r.minY + r.height * phase
            let trail = min(110, r.height * 0.35)
            let trailRect = CGRect(x: r.minX, y: scanY - trail, width: r.width, height: trail)
            layer.fill(Path(trailRect), with: .linearGradient(
                Gradient(colors: [cyan.opacity(0), cyan.opacity(0.16)]),
                startPoint: CGPoint(x: r.midX, y: trailRect.minY),
                endPoint: CGPoint(x: r.midX, y: trailRect.maxY)
            ))
            var line = Path()
            line.move(to: CGPoint(x: r.minX, y: scanY))
            line.addLine(to: CGPoint(x: r.maxX, y: scanY))
            layer.drawLayer { glow in
                glow.addFilter(.blur(radius: 4))
                glow.stroke(line, with: .color(cyan.opacity(0.9)), lineWidth: 4)
            }
            layer.stroke(line, with: .color(.white.opacity(0.85)), lineWidth: 1)

            // Glowing skeleton locked to the body, only inside the box.
            XRayBoneRenderer.render(bones, in: layer)

            // Now and then a thin glitch band flickers across.
            let tick = Int(t * 12)
            let noise = Self.hash(tick &+ window.id &* 7919)
            if noise > 0.93 {
                let gyBand = r.minY + r.height * Self.hash(tick &* 31 &+ 17)
                layer.fill(Path(CGRect(x: r.minX, y: gyBand, width: r.width, height: 2 + 4 * noise)),
                           with: .color(cyan.opacity(0.22)))
            }
        }

        // Frame color and width show what's happening: hover, moving, resizing, drawing.
        let (frameColor, frameWidth, tag): (Color, CGFloat, String?) = {
            switch window.state {
            case "hover": return (cyan, 2.5, nil)
            case "drag": return (Color(red: 1, green: 0.85, blue: 0.3), 3, "MOVING")
            case "resize": return (Color(red: 1, green: 0.55, blue: 0.25), 3, "RESIZING")
            case "draft": return (Color.white, 2, "DRAWING · let go to place")
            default: return (cyan.opacity(0.85), 1.5, nil)
            }
        }()
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: 6))
            layer.stroke(shape, with: .color(frameColor.opacity(0.8)), lineWidth: frameWidth * 3)
        }
        if window.state == "draft" {
            context.stroke(shape, with: .color(frameColor), style: StrokeStyle(lineWidth: frameWidth, dash: [8, 6]))
        } else {
            context.stroke(shape, with: .color(frameColor), lineWidth: frameWidth)
        }
        // Corner handles: pinch one to resize.
        if window.state != "draft" {
            let hs: CGFloat = window.state == "resize" || window.state == "hover" ? 14 : 10
            for c in [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                      CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)] {
                let box = CGRect(x: c.x - hs / 2, y: c.y - hs / 2, width: hs, height: hs)
                context.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(frameColor))
                context.stroke(Path(roundedRect: box, cornerRadius: 3), with: .color(.black.opacity(0.6)), lineWidth: 1)
            }
        }
        if let tag {
            context.draw(
                Text(tag).font(.system(size: 11, weight: .heavy, design: .rounded)).foregroundColor(frameColor),
                at: CGPoint(x: r.midX, y: r.maxY + 14)
            )
        }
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

    /// Cheap repeatable noise in 0...1.
    static func hash(_ n: Int) -> Double {
        var x = UInt64(bitPattern: Int64(n)) &* 0x9E37_79B9_7F4A_7C15
        x ^= x >> 29
        x = x &* 0xBF58_476D_1CE4_E5B9
        x ^= x >> 32
        return Double(x % 10_000) / 10_000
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
            // Red: what the tracker saw this frame. Green: the smoothed points the app uses.
            for j in track.hand.rawJoints {
                let r = CGRect(x: j.x - 2.5, y: j.y - 2.5, width: 5, height: 5)
                context.fill(Path(ellipseIn: r), with: .color(.red.opacity(0.85)))
            }
            for j in track.hand.joints {
                let r = CGRect(x: j.x - 3, y: j.y - 3, width: 6, height: 6)
                context.stroke(Path(ellipseIn: r), with: .color(.green), lineWidth: 1.5)
            }
            let held = track.missingMs > 0 ? "  holding \(Int(track.missingMs)) ms" : ""
            let pinch = track.pinching ? "  PINCH" : (track.fourFingerPinching ? "  FOUR" : "")
            let label = "hand \(track.id)  conf \(String(format: "%.2f", track.hand.confidence))  "
                + "\(controller.trackingFPS) fps\(pinch)\(held)"
            let w = track.hand.joint(.wrist)
            context.draw(
                Text(label).font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(track.missingMs > 0 ? .orange : .green),
                at: CGPoint(x: w.x, y: w.y + 22)
            )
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
        if controller.tool == .xray, !track.pinching, controller.draftWindow == nil {
            // Say what a pinch here would do.
            let hint: String = {
                for w in controller.windows.reversed() {
                    if Geometry.hitCorner(pinch, w.rect, threshold: 34) != nil { return "pinch to resize" }
                    if Geometry.pointInRect(pinch, w.rect) { return "pinch to move" }
                }
                return "pinch and drag to draw a box"
            }()
            context.draw(
                Text(hint).font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(0.9)),
                at: CGPoint(x: pinch.x, y: pinch.y - 26)
            )
        }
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
