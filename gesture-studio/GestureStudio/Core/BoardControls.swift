import Foundation

/// Something on screen you press by holding a fingertip on it (or clicking it).
public struct BoardTarget: Equatable, Sendable, Identifiable {
    public enum Action: Equatable, Sendable {
        case clearBoard
        case deleteString(Int)
        case toggleXRay
        case closeXRay
        case selectInstrument(Instrument)
        case toggleCursor
    }

    public var id: String
    public var rect: CGRectLike
    public var action: Action

    public init(id: String, rect: CGRectLike, action: Action) {
        self.id = id
        self.rect = rect
        self.action = action
    }
}

/// Layout of the buttons and delete handles, shared by gestures and drawing.
public enum BoardLayout {
    public static let buttonSize = Vec2(120, 40)
    public static let buttonGap = 10.0
    public static let margin = 20.0
    public static let handleSize = 30.0

    public static func buttons() -> [BoardTarget] {
        [
            BoardTarget(
                id: "clear",
                rect: CGRectLike(x: margin, y: margin, w: buttonSize.x, h: buttonSize.y),
                action: .clearBoard
            ),
            BoardTarget(
                id: "xray",
                rect: CGRectLike(x: margin + buttonSize.x + buttonGap, y: margin, w: buttonSize.x, h: buttonSize.y),
                action: .toggleXRay
            ),
            BoardTarget(
                id: "cursor",
                rect: CGRectLike(x: margin + 2 * (buttonSize.x + buttonGap), y: margin, w: buttonSize.x, h: buttonSize.y),
                action: .toggleCursor
            ),
        ]
    }

    /// Delete handle beside a string's middle, on the upper side of the string.
    public static func deleteHandle(for s: HarpString) -> CGRectLike {
        let len = max(s.length, 1e-6)
        var normal = Vec2(-(s.b.y - s.a.y) / len, (s.b.x - s.a.x) / len)
        if normal.y > 0 { normal = normal * -1 }
        let c = s.mid + normal * 34
        return CGRectLike(x: c.x - handleSize / 2, y: c.y - handleSize / 2, w: handleSize, h: handleSize)
    }

    public static let instrumentButtonSize = Vec2(92, 32)

    /// Acoustic / Electric / Harp picker in the top-right corner.
    public static func instrumentButtons(viewWidth: Double) -> [BoardTarget] {
        let all = Instrument.allCases
        let gap = 6.0
        let total = Double(all.count) * instrumentButtonSize.x + Double(all.count - 1) * gap
        var x = viewWidth - margin - total
        var out: [BoardTarget] = []
        for i in all {
            out.append(BoardTarget(
                id: "sound.\(i.rawValue)",
                rect: CGRectLike(x: x, y: margin + 4, w: instrumentButtonSize.x, h: instrumentButtonSize.y),
                action: .selectInstrument(i)
            ))
            x += instrumentButtonSize.x + gap
        }
        return out
    }

    public static func targets(strings: [HarpString], xray: XRayWindow = XRayWindow(), viewWidth: Double? = nil) -> [BoardTarget] {
        var out = buttons()
        if let viewWidth { out += instrumentButtons(viewWidth: viewWidth) }
        if xray.isOpen {
            out.append(BoardTarget(id: "xray.close", rect: xray.closeHandle, action: .closeXRay))
        }
        for s in strings {
            out.append(BoardTarget(id: "del.string.\(s.id)", rect: deleteHandle(for: s), action: .deleteString(s.id)))
        }
        return out
    }
}

/// Hold a fingertip on a target for `holdMs` to press it. Each press needs the
/// fingertip to leave and come back, so holding still never repeats.
public struct DwellPress: Equatable, Sendable {
    public var holdMs: Double = 650
    /// Extra reach around each target, in points.
    public var pad: Double = 8
    /// 0...1 fill for each target a fingertip is on.
    public private(set) var progress: [String: Double] = [:]
    private var heldMs: [String: Double] = [:]
    private var spent: Set<String> = []

    public init(holdMs: Double = 650) {
        self.holdMs = holdMs
    }

    public mutating func reset() {
        progress = [:]
        heldMs = [:]
        spent = []
    }

    /// Returns the targets pressed this frame.
    public mutating func update(targets: [BoardTarget], fingertips: [Vec2], dtMs: Double) -> [BoardTarget] {
        var touched = Set<String>()
        for t in targets {
            let area = Geometry.expandRect(t.rect, pad: pad)
            if fingertips.contains(where: { Geometry.pointInRect($0, area) }) {
                touched.insert(t.id)
            }
        }
        var fired: [BoardTarget] = []
        var nextHeld: [String: Double] = [:]
        var nextProgress: [String: Double] = [:]
        for t in targets where touched.contains(t.id) {
            if spent.contains(t.id) { continue }
            let held = (heldMs[t.id] ?? 0) + max(0, dtMs)
            if held >= holdMs {
                fired.append(t)
                spent.insert(t.id)
            } else {
                nextHeld[t.id] = held
                nextProgress[t.id] = held / holdMs
            }
        }
        spent = spent.intersection(touched)
        heldMs = nextHeld
        progress = nextProgress
        return fired
    }
}
