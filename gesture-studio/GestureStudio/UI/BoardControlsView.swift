import SwiftUI

/// The slim top bar (Clear, X-ray, Control mode, and the sound picker) plus the ✕
/// delete handles. Press with the mouse, or hold a fingertip on one until it fills.
struct BoardControlsView: View {
    @EnvironmentObject private var controller: StudioController

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                topBar
                ForEach(BoardLayout.buttons()) { target in
                    button(target)
                }
                soundPicker(BoardLayout.instrumentButtons(viewWidth: Double(geo.size.width)))
                if controller.xrayOpen {
                    handle(BoardTarget(id: "xray.close", rect: controller.xrayCloseHandle, action: .closeXRay))
                }
                ForEach(controller.strings) { string in
                    handle(BoardTarget(
                        id: "del.string.\(string.id)",
                        rect: BoardLayout.deleteHandle(for: string),
                        action: .deleteString(string.id)
                    ))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var topBar: some View {
        Rectangle()
            .fill(LinearGradient(colors: [.black.opacity(0.7), .black.opacity(0.5)], startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }
            .frame(height: BoardLayout.barHeight)
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
    }

    private func style(_ target: BoardTarget) -> (title: String, icon: String, accent: Color, on: Bool) {
        switch target.action {
        case .clearBoard: return ("Clear", "trash", Theme.danger, false)
        case .toggleXRay: return ("X-ray", "figure.stand", Theme.studio, controller.xrayOpen)
        case .toggleCursor: return ("Control mode", "cursorarrow.rays", Theme.control, controller.cursorMode)
        default: return ("", "", .white, false)
        }
    }

    private func button(_ target: BoardTarget) -> some View {
        let s = style(target)
        let progress = controller.dwellProgress[target.id] ?? 0
        return Button {
            controller.perform(target.action)
        } label: {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 8).fill(s.on ? s.accent.opacity(0.28) : Theme.fill)
                RoundedRectangle(cornerRadius: 8).fill(s.accent.opacity(0.4)).frame(width: target.rect.w * progress)
                RoundedRectangle(cornerRadius: 8).strokeBorder(s.on || progress > 0 ? s.accent.opacity(0.9) : Theme.line, lineWidth: 1)
                HStack(spacing: 6) {
                    Image(systemName: s.icon).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(s.accent)
                    Text(s.title).font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
            }
            .frame(width: target.rect.w, height: target.rect.h)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .position(x: target.rect.center.x, y: target.rect.center.y)
    }

    /// Acoustic / Electric / Harp as one joined control.
    private func soundPicker(_ targets: [BoardTarget]) -> some View {
        guard let first = targets.first, let last = targets.last else { return AnyView(EmptyView()) }
        let frame = CGRect(x: first.rect.x, y: first.rect.y, width: last.rect.maxX - first.rect.x, height: first.rect.h)
        return AnyView(ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 9).fill(Theme.fill)
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.line, lineWidth: 1))
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
            ForEach(targets) { target in
                segment(target)
            }
        })
    }

    private func segment(_ target: BoardTarget) -> some View {
        guard case let .selectInstrument(inst) = target.action else { return AnyView(EmptyView()) }
        let selected = controller.instrument == inst
        let progress = controller.dwellProgress[target.id] ?? 0
        return AnyView(Button {
            controller.perform(target.action)
        } label: {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 7).fill(selected ? Theme.sound.opacity(0.42) : .clear)
                RoundedRectangle(cornerRadius: 7).fill(Theme.sound.opacity(0.35)).frame(width: (target.rect.w - 6) * progress)
                Text(inst.title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(.white.opacity(selected ? 1 : 0.75))
                    .frame(maxWidth: .infinity)
            }
            .padding(3)
            .frame(width: target.rect.w, height: target.rect.h)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .position(x: target.rect.center.x, y: target.rect.center.y)
        .help("Sound: \(inst.title)"))
    }

    private func handle(_ target: BoardTarget) -> some View {
        let progress = controller.dwellProgress[target.id] ?? 0
        return Button {
            controller.perform(target.action)
        } label: {
            ZStack {
                Circle().fill(Color.black.opacity(0.6))
                Circle().stroke(Theme.danger.opacity(0.35), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(Theme.danger, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(progress > 0 ? Theme.danger : .white.opacity(0.85))
            }
            .frame(width: target.rect.w, height: target.rect.h)
        }
        .buttonStyle(.plain)
        .position(x: target.rect.center.x, y: target.rect.center.y)
        .help("Delete")
    }
}
