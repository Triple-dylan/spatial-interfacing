import SwiftUI

/// Tool buttons, clear button and ✕ delete handles. Press with the mouse, or
/// hold an open fingertip on one until its ring fills.
struct BoardControlsView: View {
    @EnvironmentObject private var controller: StudioController

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(BoardLayout.buttons()) { target in
                button(target)
            }
            ForEach(controller.windows) { window in
                handle(BoardTarget(
                    id: "del.window.\(window.id)",
                    rect: BoardLayout.deleteHandle(for: window),
                    action: .deleteWindow(window.id)
                ))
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

    private func isSelected(_ target: BoardTarget) -> Bool {
        if case let .selectTool(tool) = target.action { return tool == controller.tool }
        return false
    }

    private func title(_ target: BoardTarget) -> String {
        switch target.action {
        case let .selectTool(tool): return tool.label
        case .clearBoard: return "Clear board"
        default: return ""
        }
    }

    private func button(_ target: BoardTarget) -> some View {
        let selected = isSelected(target)
        let progress = controller.dwellProgress[target.id] ?? 0
        let isClear = target.action == .clearBoard
        let accent: Color = isClear ? Color(red: 1, green: 0.35, blue: 0.45) : Color(red: 0.45, green: 0.95, blue: 1)
        return Button {
            controller.perform(target.action)
        } label: {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 12)
                    .fill(selected ? accent.opacity(0.35) : Color.black.opacity(0.55))
                RoundedRectangle(cornerRadius: 12)
                    .fill(accent.opacity(0.45))
                    .frame(width: target.rect.w * progress)
                RoundedRectangle(cornerRadius: 12)
                    .stroke(accent.opacity(selected || progress > 0 ? 1 : 0.55), lineWidth: selected ? 2 : 1)
                Text(title(target))
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
            }
            .frame(width: target.rect.w, height: target.rect.h)
            .shadow(color: accent.opacity(selected ? 0.8 : 0), radius: 8)
        }
        .buttonStyle(.plain)
        .position(x: target.rect.center.x, y: target.rect.center.y)
    }

    private func handle(_ target: BoardTarget) -> some View {
        let progress = controller.dwellProgress[target.id] ?? 0
        let red = Color(red: 1, green: 0.3, blue: 0.4)
        return Button {
            controller.perform(target.action)
        } label: {
            ZStack {
                Circle().fill(Color.black.opacity(0.6))
                Circle().stroke(red.opacity(0.35), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(red, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(progress > 0 ? red : .white.opacity(0.85))
            }
            .frame(width: target.rect.w, height: target.rect.h)
        }
        .buttonStyle(.plain)
        .position(x: target.rect.center.x, y: target.rect.center.y)
        .help("Delete")
    }
}
