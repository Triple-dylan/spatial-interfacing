import Foundation

public enum GestureEvent: Equatable, Sendable {
    case pinchStart(trackID: Int)
    case pinchEnd(trackID: Int)
    case fourFingerStart(trackID: Int)
    case fourFingerEnd(trackID: Int)
    case stringCreated(id: Int, length: Double, note: String)
    case stringCommitted(id: Int, length: Double, note: String)
    case stringDeleted(id: Int)
    /// `velocity` is 0...1 from how fast the fingertip crossed the string.
    case pluck(stringID: Int, freq: Double, trackID: Int, tip: TipKind, velocity: Double = 0.7)
    case windowCreated(id: Int)
    case windowLocked(id: Int, rect: CGRectLike)
    case windowDeleted(id: Int)
    case grabStart(kind: GrabKind, id: Int, trackID: Int)
    case grabRelease(kind: GrabKind, id: Int, trackID: Int)
    case toolSelected(BoardTool)
    case boardCleared
}

public enum TipKind: String, Sendable, Equatable {
    case index
    case middle
    case ring
    case little
}

public enum GrabKind: String, Sendable, Equatable {
    case string
    case window
}

/// Deduplicates edge-triggered gesture events within a processing pass.
public struct GestureEventCollector {
    private var emitted = Set<String>()
    public private(set) var events: [GestureEvent] = []

    public init() {}

    public mutating func reset() {
        emitted.removeAll(keepingCapacity: true)
        events.removeAll(keepingCapacity: true)
    }

    public mutating func emit(_ event: GestureEvent) {
        let key = Self.key(event)
        guard emitted.insert(key).inserted else { return }
        events.append(event)
    }

    private static func key(_ event: GestureEvent) -> String {
        switch event {
        case let .pinchStart(id): return "pinchStart:\(id)"
        case let .pinchEnd(id): return "pinchEnd:\(id)"
        case let .fourFingerStart(id): return "fourStart:\(id)"
        case let .fourFingerEnd(id): return "fourEnd:\(id)"
        case let .stringCreated(id, _, _): return "stringCreated:\(id)"
        case let .stringCommitted(id, _, _): return "stringCommitted:\(id)"
        case let .stringDeleted(id): return "stringDeleted:\(id)"
        case let .pluck(sid, _, tid, tip, _): return "pluck:\(sid):\(tid):\(tip.rawValue)"
        case let .windowCreated(id): return "windowCreated:\(id)"
        case let .windowLocked(id, _): return "windowLocked:\(id)"
        case let .windowDeleted(id): return "windowDeleted:\(id)"
        case let .grabStart(kind, id, tid): return "grabStart:\(kind.rawValue):\(id):\(tid)"
        case let .grabRelease(kind, id, tid): return "grabRelease:\(kind.rawValue):\(id):\(tid)"
        case let .toolSelected(tool): return "tool:\(tool.rawValue)"
        case .boardCleared: return "boardCleared"
        }
    }
}
