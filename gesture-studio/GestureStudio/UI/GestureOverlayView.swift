import SwiftUI

/// Overlay: pinch rings, four-dot clusters, strings, x-ray windows, trash. No skeletons outside x-ray.
struct GestureOverlayView: View {
    @EnvironmentObject private var controller: StudioController

    var body: some View {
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
        // X-ray plate: dark cyan inverted look (placeholder tint; Metal/CI filter applied in host when available).
        context.fill(Path(roundedRect: r, cornerRadius: 4), with: .color(Color.cyan.opacity(0.18)))
        context.stroke(Path(roundedRect: r, cornerRadius: 4), with: .color(.cyan.opacity(0.85)), lineWidth: 2)

        // Bones only inside the window.
        for track in controller.tracks where track.missingMs == 0 {
            drawBones(track, clip: r, context: &context)
        }
    }

    private func drawBones(_ track: HandTrack, clip: CGRect, context: inout GraphicsContext) {
        let connections: [(JointIndex, JointIndex)] = [
            (.wrist, .thumbCMC), (.thumbCMC, .thumbMP), (.thumbMP, .thumbIP), (.thumbIP, .thumbTip),
            (.wrist, .indexMCP), (.indexMCP, .indexPIP), (.indexPIP, .indexDIP), (.indexDIP, .indexTip),
            (.wrist, .middleMCP), (.middleMCP, .middlePIP), (.middlePIP, .middleDIP), (.middleDIP, .middleTip),
            (.wrist, .ringMCP), (.ringMCP, .ringPIP), (.ringPIP, .ringDIP), (.ringDIP, .ringTip),
            (.wrist, .littleMCP), (.littleMCP, .littlePIP), (.littlePIP, .littleDIP), (.littleDIP, .littleTip),
        ]
        context.drawLayer { layer in
            layer.clip(to: Path(clip))
            for (a, b) in connections {
                var path = Path()
                path.move(to: track.hand.joint(a).cgPoint)
                path.addLine(to: track.hand.joint(b).cgPoint)
                layer.stroke(path, with: .color(.white.opacity(0.95)), style: StrokeStyle(lineWidth: 4, lineCap: .round))
            }
        }
    }

    private func drawString(_ string: HarpString, context: inout GraphicsContext) {
        var path = Path()
        path.move(to: string.a.cgPoint)
        let wobble = sin(string.flash * .pi) * 4 * string.flash
        let mid = string.mid
        path.addQuadCurve(to: string.b.cgPoint, control: CGPoint(x: mid.x, y: mid.y + wobble))
        let glow = string.near || string.flash > 0.05
        context.stroke(
            path,
            with: .color(glow ? Color.orange.opacity(0.95) : Color.white.opacity(0.85)),
            style: StrokeStyle(lineWidth: glow ? 3.5 : 2.2, lineCap: .round)
        )
        if !string.noteName.isEmpty {
            context.draw(
                Text(string.noteName).font(.system(size: 11, weight: .semibold)).foregroundColor(.white.opacity(0.8)),
                at: CGPoint(x: mid.x, y: mid.y - 14)
            )
        }
    }

    private func drawDraftString(_ draft: StringDraft, note: String, context: inout GraphicsContext) {
        var path = Path()
        path.move(to: draft.a.cgPoint)
        path.addLine(to: draft.b.cgPoint)
        context.stroke(path, with: .color(.yellow.opacity(0.9)), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
        if !note.isEmpty {
            let mid = Geometry.midpoint(draft.a, draft.b)
            context.draw(
                Text(note).font(.system(size: 14, weight: .bold)).foregroundColor(.yellow),
                at: mid.cgPoint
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
