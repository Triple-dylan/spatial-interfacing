import Foundation

/// Top-level pure gesture session. Feed each `HandFrame` through `process` once.
public struct StudioSession {
    public var handTracker = HandTracker()
    public var strings: StringWorld
    public var windows: WindowWorld
    public var sequencer = FrameSequencer()
    public var viewSize: Vec2
    /// What a one-hand pinch-and-stretch draws.
    public private(set) var tool: BoardTool = .strings
    /// Fingertip holds on buttons and delete handles.
    public var dwell = DwellPress()
    private var lastFrameMs: Double?

    public init(viewSize: Vec2 = Vec2(1280, 800)) {
        self.viewSize = viewSize
        self.strings = StringWorld(viewSize: viewSize)
        self.windows = WindowWorld(viewSize: viewSize)
    }

    public mutating func resize(to size: Vec2) {
        viewSize = size
        strings.resize(to: size)
        windows.viewSize = size
    }

    /// Process a frame at most once (by sequence). Returns emitted events.
    public mutating func process(_ frame: HandFrame) -> [GestureEvent] {
        guard let fresh = sequencer.consume(frame) else { return [] }
        return processFresh(fresh)
    }

    public mutating func selectTool(_ tool: BoardTool) {
        self.tool = tool
        windows.drawWithPinch = tool == .xray
    }

    /// Wipe every string and X-ray box.
    public mutating func clearBoard() {
        strings.clear()
        windows.clear()
    }

    /// Buttons and delete handles on screen right now.
    public var targets: [BoardTarget] {
        BoardLayout.targets(strings: strings.strings, windows: windows.windows)
    }

    /// Run a button or delete handle, from a fingertip hold or a mouse click.
    public mutating func perform(_ action: BoardTarget.Action) -> [GestureEvent] {
        switch action {
        case let .selectTool(tool):
            selectTool(tool)
            return [.toolSelected(tool)]
        case .clearBoard:
            clearBoard()
            return [.boardCleared]
        case let .deleteString(id):
            return strings.deleteString(id: id) ? [.stringDeleted(id: id)] : []
        case let .deleteWindow(id):
            return windows.deleteWindow(id: id) ? [.windowDeleted(id: id)] : []
        }
    }

    /// Bypass sequencer — used when the caller already consumed the frame.
    public mutating func processFresh(_ frame: HandFrame) -> [GestureEvent] {
        let nowMs = frame.timestamp * 1000
        var events: [GestureEvent] = []
        let dtMs = lastFrameMs.map { Geometry.clamp(nowMs - $0, 0, 200) } ?? 0
        lastFrameMs = nowMs

        // Open-hand index fingertips press buttons and delete handles by holding still on them.
        let fingertips = frame.tracks
            .filter { $0.missingMs == 0 && !$0.pinching && !$0.fourFingerPinching }
            .map { $0.hand.rawJoint(.indexTip) }
        let pressed = dwell.update(targets: targets, fingertips: fingertips, dtMs: dtMs)
        for target in pressed {
            events.append(contentsOf: perform(target.action))
        }

        // Windows take hit-test priority: if a pinch starts inside a window, strings ignore it.
        let windowEvents = windows.update(tracks: frame.tracks, nowMs: nowMs)
        events.append(contentsOf: windowEvents)

        let windowBusyTrackIDs: Set<Int> = {
            var ids = Set<Int>()
            if let e = windows.edit {
                ids.insert(e.trackID)
                e.trackIDs?.forEach { ids.insert($0) }
            }
            if let d = windows.draft {
                ids.insert(d.trackID)
            }
            if let partner = windows.pairPartner {
                ids.insert(partner)
            }
            return ids
        }()
        // A one-hand string that turned into a two-hand box is dropped.
        if let d = strings.draft, windowBusyTrackIDs.contains(d.trackID) {
            strings.cancelDraft()
        }

        let stringTracks = frame.tracks.map { track -> HandTrack in
            var t = track
            if windowBusyTrackIDs.contains(t.id) {
                // Suppress string pinch edges for tracks owned by window interaction.
                t.pinchStarted = false
                t.pinchEnded = false
                t.pinching = false
            }
            return t
        }
        let stringEvents = strings.update(tracks: stringTracks, nowMs: nowMs)
        // Windows already emitted pinch / four-finger edges — drop duplicates from strings.
        for event in stringEvents {
            switch event {
            case .pinchStart, .pinchEnd, .fourFingerStart, .fourFingerEnd:
                continue
            default:
                events.append(event)
            }
        }
        return events
    }

    /// Ingest raw observations: assign stable IDs, then process once.
    public mutating func ingest(
        observations: [ObservedHand],
        sequence: UInt64,
        timestamp: TimeInterval,
        dt: Double
    ) -> [GestureEvent] {
        let tracks = handTracker.update(
            observations: observations,
            sequence: sequence,
            timestamp: timestamp,
            dt: dt
        )
        let frame = HandFrame(
            sequence: sequence,
            timestamp: timestamp,
            tracks: tracks,
            viewSize: viewSize
        )
        return process(frame)
    }
}

/// Helpers to build synthetic hands for tests and demos.
public enum HandFixtures {
    public static func openHand(
        at point: Vec2,
        pinching: Bool = false,
        fourFinger: Bool = false,
        chirality: HandChirality = .right,
        scale: Double = 1.0
    ) -> ObservedHand {
        var joints = [Vec2](repeating: .zero, count: 21)
        let s = 100.0 * scale
        // Wrist below, middle MCP above → handSize ≈ s
        joints[0] = point + Vec2(0, s * 0.5)          // wrist
        joints[9] = point + Vec2(0, -s * 0.5)         // middle MCP
        joints[5] = point + Vec2(-s * 0.15, -s * 0.3) // index MCP
        joints[13] = point + Vec2(s * 0.15, -s * 0.3) // ring MCP
        joints[17] = point + Vec2(s * 0.3, -s * 0.2)  // little MCP

        if fourFinger {
            let c = point
            joints[4] = c + Vec2(-4, -4)
            joints[8] = c + Vec2(4, -4)
            joints[12] = c + Vec2(4, 4)
            joints[16] = c + Vec2(-4, 4)
        } else if pinching {
            joints[4] = point + Vec2(-6, 0)   // thumb tip
            joints[8] = point + Vec2(6, 0)    // index tip
            // Middle/ring clearly away
            joints[12] = point + Vec2(0, -s * 0.7)
            joints[16] = point + Vec2(s * 0.4, -s * 0.5)
        } else {
            joints[4] = point + Vec2(-s * 0.45, 0)
            joints[8] = point
            joints[12] = point + Vec2(s * 0.05, -s * 0.55)
            joints[16] = point + Vec2(s * 0.35, -s * 0.45)
        }

        // Fill remaining joints near their MCP/tip for completeness.
        for i in 1..<21 where joints[i] == .zero {
            joints[i] = point + Vec2(Double(i) * 0.5, Double(i) * 0.3)
        }
        // Re-apply critical tips after fill.
        if fourFinger {
            let c = point
            joints[4] = c + Vec2(-4, -4)
            joints[8] = c + Vec2(4, -4)
            joints[12] = c + Vec2(4, 4)
            joints[16] = c + Vec2(-4, 4)
        } else if pinching {
            joints[4] = point + Vec2(-6, 0)
            joints[8] = point + Vec2(6, 0)
            joints[12] = point + Vec2(0, -s * 0.7)
            joints[16] = point + Vec2(s * 0.4, -s * 0.5)
            joints[0] = point + Vec2(0, s * 0.5)
            joints[9] = point + Vec2(0, -s * 0.5)
        } else {
            joints[4] = point + Vec2(-s * 0.45, 0)
            joints[8] = point
            joints[12] = point + Vec2(s * 0.05, -s * 0.55)
            joints[16] = point + Vec2(s * 0.35, -s * 0.45)
            joints[0] = point + Vec2(0, s * 0.5)
            joints[9] = point + Vec2(0, -s * 0.5)
        }

        return ObservedHand(joints: joints, rawJoints: joints, chirality: chirality)
    }

    /// Shift joints so pinch midpoint lands on `point`.
    public static func pinchingHand(at point: Vec2, chirality: HandChirality = .right) -> ObservedHand {
        var hand = openHand(at: point, pinching: true, chirality: chirality)
        let mid = Geometry.midpoint(hand.rawJoint(.thumbTip), hand.rawJoint(.indexTip))
        let delta = point - mid
        hand.joints = hand.joints.map { $0 + delta }
        hand.rawJoints = hand.rawJoints.map { $0 + delta }
        return hand
    }
}
