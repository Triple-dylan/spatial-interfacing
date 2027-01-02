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
    /// The slim bar across the top of the window.
    public static let barHeight = 56.0
    public static let controlHeight = 32.0
    public static let buttonGap = 8.0
    public static let margin = 16.0
    public static let handleSize = 30.0
    public static let iconButtonSize = 32.0

    /// Clear, X-ray and Control mode, left side of the top bar.
    public static func buttons() -> [BoardTarget] {
        let y = (barHeight - controlHeight) / 2
        var x = margin
        var out: [BoardTarget] = []
        for (id, width, action) in [("clear", 100.0, BoardTarget.Action.clearBoard),
                                    ("xray", 92.0, .toggleXRay),
                                    ("cursor", 136.0, .toggleCursor)] {
            out.append(BoardTarget(id: id, rect: CGRectLike(x: x, y: y, w: width, h: controlHeight), action: action))
            x += width + buttonGap
        }
        return out
    }

    /// The settings gear, far right of the top bar, with the help button beside it.
    public static func gearButton(viewWidth: Double) -> CGRectLike {
        CGRectLike(x: viewWidth - margin - iconButtonSize, y: (barHeight - iconButtonSize) / 2, w: iconButtonSize, h: iconButtonSize)
    }

    public static func helpButton(viewWidth: Double) -> CGRectLike {
        let g = gearButton(viewWidth: viewWidth)
        return CGRectLike(x: g.x - buttonGap - iconButtonSize, y: g.y, w: iconButtonSize, h: iconButtonSize)
    }

    /// Room kept at the right of the bar for the help and settings buttons.
    public static let instrumentRightInset = margin + 2 * iconButtonSize + 2 * buttonGap + 4

    /// Delete handle beside a string's middle, on the upper side of the string.
    public static func deleteHandle(for s: HarpString) -> CGRectLike {
        let len = max(s.length, 1e-6)
        var normal = Vec2(-(s.b.y - s.a.y) / len, (s.b.x - s.a.x) / len)
        if normal.y > 0 { normal = normal * -1 }
        let c = s.mid + normal * 34
        return CGRectLike(x: c.x - handleSize / 2, y: c.y - handleSize / 2, w: handleSize, h: handleSize)
    }

    public static let instrumentButtonSize = Vec2(84, 32)

    /// Acoustic / Electric / Harp, one joined control at the right of the top bar.
    public static func instrumentButtons(viewWidth: Double) -> [BoardTarget] {
        let all = Instrument.allCases
        let total = Double(all.count) * instrumentButtonSize.x
        var x = viewWidth - instrumentRightInset - total
        let y = (barHeight - instrumentButtonSize.y) / 2
        var out: [BoardTarget] = []
        for i in all {
            out.append(BoardTarget(
                id: "sound.\(i.rawValue)",
                rect: CGRectLike(x: x, y: y, w: instrumentButtonSize.x, h: instrumentButtonSize.y),
                action: .selectInstrument(i)
            ))
            x += instrumentButtonSize.x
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
