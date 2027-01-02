import AppKit
import CoreGraphics
import Foundation

/// Posts real mouse events: moves the Mac's cursor and clicks. Needs the same
/// Accessibility permission as moving windows.
@MainActor
public final class CursorDriver {
    private var current: CGPoint?
    private var buttonDown = false

    public init() {}

    /// The main screen in the cursor's coordinates (top-left origin).
    private static var mainBounds: CGRect { CGDisplayBounds(CGMainDisplayID()) }

    public var position: CGPoint? { current }
    public var isPressed: Bool { buttonDown }

    /// Glide toward `target` (0…1 across the main screen); call every display frame.
    public func glide(toward target: Vec2) {
        let b = Self.mainBounds
        let goal = CGPoint(x: b.minX + CGFloat(target.x) * (b.width - 1), y: b.minY + CGFloat(target.y) * (b.height - 1))
        let from = current ?? goal
        let next = CGPoint(x: from.x + (goal.x - from.x) * 0.45, y: from.y + (goal.y - from.y) * 0.45)
        if let c = current, abs(c.x - next.x) < 0.3, abs(c.y - next.y) < 0.3 { return }
        current = next
        post(buttonDown ? .leftMouseDragged : .mouseMoved, at: next)
    }

    public func perform(_ m: GestureCursor.Mouse) {
        guard let p = current else { return }
        switch m {
        case .click:
            post(.leftMouseDown, at: p)
            post(.leftMouseUp, at: p)
        case .down:
            buttonDown = true
            post(.leftMouseDown, at: p)
        case .up:
            buttonDown = false
            post(.leftMouseUp, at: p)
        }
    }

    public func release() {
        if buttonDown, let p = current { post(.leftMouseUp, at: p) }
        buttonDown = false
        current = nil
    }

    private func post(_ type: CGEventType, at p: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    }
}
