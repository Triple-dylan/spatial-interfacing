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

    /// The screen size the cursor maps onto, in points.
    public static var screenSize: Vec2 {
        let b = mainBounds
        return Vec2(Double(b.width), Double(b.height))
    }

    /// Move to `target` (0…1 across the main screen) every display frame. Between
    /// camera frames it carries on along `velocity` (up to 50 ms) so the cursor
    /// moves smoothly at the display's rate without trailing behind your hand.
    public func glide(toward target: Vec2, velocity: Vec2 = .zero, ageSeconds: Double = 0) {
        let b = Self.mainBounds
        let ahead = min(max(ageSeconds, 0), 0.05)
        let tx = Geometry.clamp(target.x + velocity.x * ahead, 0, 1)
        let ty = Geometry.clamp(target.y + velocity.y * ahead, 0, 1)
        let goal = CGPoint(x: b.minX + CGFloat(tx) * (b.width - 1), y: b.minY + CGFloat(ty) * (b.height - 1))
        let from = current ?? goal
        // A light touch of easing only to hide single-pixel steps; a held
        // (frozen) target is reached exactly.
        let still = velocity == .zero
        let k: CGFloat = still ? 1 : 0.8
        let next = CGPoint(x: from.x + (goal.x - from.x) * k, y: from.y + (goal.y - from.y) * k)
        if let c = current, abs(c.x - next.x) < 0.25, abs(c.y - next.y) < 0.25 { return }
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
