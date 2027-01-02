import SwiftUI

/// Fills around your hand while you hold a peace sign to switch modes.
struct ModeSwitchRing: View {
    @EnvironmentObject private var controller: StudioController

    var body: some View {
        GeometryReader { _ in
            if let p = controller.modeSwitchPoint, controller.modeSwitchProgress > 0 {
                let orange = Color(red: 1.0, green: 0.55, blue: 0.15)
                ZStack {
                    Circle().stroke(Color.white.opacity(0.25), lineWidth: 6)
                    Circle()
                        .trim(from: 0, to: controller.modeSwitchProgress)
                        .stroke(orange, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .shadow(color: orange, radius: 6)
                    Text(controller.cursorMode ? "Studio" : "Control")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
                .frame(width: 84, height: 84)
                .position(x: p.x, y: p.y)
            }
        }
    }
}
