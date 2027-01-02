import SwiftUI

/// The X-ray window: the live X-ray picture, its frame, and a ✕ to close it.
struct XRayWindowView: View {
    @EnvironmentObject private var controller: StudioController

    private let frameColor = Color(red: 0.59, green: 0.88, blue: 1.0)

    var body: some View {
        if controller.xrayOpen {
            let r = controller.xrayRect
            ZStack(alignment: .topLeading) {
                Group {
                    if let img = controller.xrayImage {
                        Image(decorative: img, scale: 1)
                            .resizable()
                            .interpolation(.high)
                    } else {
                        Color(red: 0.004, green: 0.012, blue: 0.024)
                    }
                }
                .frame(width: r.w, height: r.h)

                Rectangle()
                    .stroke(frameColor.opacity(controller.xrayGrabbed ? 0.9 : 0.42), lineWidth: 1)
                    .frame(width: r.w, height: r.h)
                CornerBrackets(length: min(34, min(r.w, r.h) * 0.18))
                    .stroke(frameColor, style: StrokeStyle(lineWidth: controller.xrayGrabbed ? 4 : 3, lineCap: .square))
                    .frame(width: r.w, height: r.h)
                    .shadow(color: frameColor.opacity(0.6), radius: 6)

                Text("X-RAY")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .tracking(2)
                    .foregroundStyle(frameColor.opacity(0.9))
                    .padding(.leading, 14)
                    .padding(.top, 12)

                if !controller.xrayHint.isEmpty {
                    Text(controller.xrayHint)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.center)
                        .frame(width: r.w - 24, height: r.h)
                        .padding(.horizontal, 12)
                }
            }
            .frame(width: r.w, height: r.h, alignment: .topLeading)
            .clipped()
            .position(x: r.x + r.w / 2, y: r.y + r.h / 2)
            .allowsHitTesting(false)
        }
    }
}

/// Four L-shaped corner marks.
struct CornerBrackets: Shape {
    var length: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let l = length
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + l)); p.addLine(to: CGPoint(x: rect.minX, y: rect.minY)); p.addLine(to: CGPoint(x: rect.minX + l, y: rect.minY))
        p.move(to: CGPoint(x: rect.maxX - l, y: rect.minY)); p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY)); p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + l))
        p.move(to: CGPoint(x: rect.maxX, y: rect.maxY - l)); p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY)); p.addLine(to: CGPoint(x: rect.maxX - l, y: rect.maxY))
        p.move(to: CGPoint(x: rect.minX + l, y: rect.maxY)); p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY)); p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - l))
        return p
    }
}
