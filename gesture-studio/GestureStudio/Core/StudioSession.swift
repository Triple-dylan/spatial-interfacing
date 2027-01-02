import Foundation

/// Top-level pure gesture session. Feed each `HandFrame` through `process` once.
public struct StudioSession {
    public var handTracker = HandTracker()
    public var strings: StringWorld
    public var sequencer = FrameSequencer()
    public var viewSize: Vec2
    /// Fingertip holds on buttons and delete handles.
    public var dwell = DwellPress()
    /// The X-ray window (closed until the X-ray button is pressed).
    public var xray = XRayWindow()
    /// What the strings sound like.
    public var instrument: Instrument = .default
    /// Fist to grab a window, flick to throw it onto the projector, palm push to pull it back.
    public var grab = GrabThrowTracker()
    /// Which way the projector screen lies from the main screen (picture directions).
    public var wallDirection = Vec2.zero
    /// Control mode: the hand drives the Mac's cursor instead of the strings.
    public var cursorMode = false
    public var mode: AppMode { cursorMode ? .control : .studio }
    /// Hold a peace sign for a second to switch modes.
    public var modeSwitch = PeaceSignSwitch()
    /// Learning your reach for Control mode (point at four targets).
    public var calibrating: CalibrationRun?
    public var cursor = GestureCursor()
    private var lastFrameMs: Double?

    public init(viewSize: Vec2 = Vec2(1280, 800)) {
        self.viewSize = viewSize
        self.strings = StringWorld(viewSize: viewSize)
    }

    public mutating func resize(to size: Vec2) {
        viewSize = size
        strings.resize(to: size)
        xray.fit(to: size)
    }

    /// Process a frame at most once (by sequence). Returns emitted events.
    public mutating func process(_ frame: HandFrame) -> [GestureEvent] {
        guard let fresh = sequencer.consume(frame) else { return [] }
        return processFresh(fresh)
    }

    /// Wipe every string.
    public mutating func clearBoard() {
        strings.clear()
    }

    /// Buttons and delete handles on screen right now.
    public var targets: [BoardTarget] {
        BoardLayout.targets(strings: strings.strings, xray: xray, viewWidth: viewSize.x)
    }

    /// Run a button or delete handle, from a fingertip hold or a mouse click.
    public mutating func perform(_ action: BoardTarget.Action) -> [GestureEvent] {
        switch action {
        case .clearBoard:
            clearBoard()
            return [.boardCleared]
        case let .deleteString(id):
            return strings.deleteString(id: id) ? [.stringDeleted(id: id)] : []
        case .toggleXRay:
            if xray.isOpen {
                xray.close()
                return [.xrayClosed]
            }
            xray.open(viewSize: viewSize)
            return [.xrayOpened]
        case .closeXRay:
            guard xray.isOpen else { return [] }
            xray.close()
            return [.xrayClosed]
        case .toggleCursor:
            cursorMode.toggle()
            cursor.reset()
            grab = GrabThrowTracker()
            strings.cancelDraft()
            dwell.reset()
            return [.cursorMode(cursorMode)]
        case let .selectInstrument(i):
            guard i != instrument else { return [] }
            instrument = i
            return [.instrumentChanged(i)]
        }
    }

    /// Bypass sequencer — used when the caller already consumed the frame.
    public mutating func processFresh(_ frame: HandFrame) -> [GestureEvent] {
        let nowMs = frame.timestamp * 1000
        var events: [GestureEvent] = []
        let dtMs = lastFrameMs.map { Geometry.clamp(nowMs - $0, 0, 200) } ?? 0
        lastFrameMs = nowMs

        if calibrating == nil, modeSwitch.update(tracks: frame.tracks, nowMs: nowMs) {
            events.append(contentsOf: perform(.toggleCursor))
            return events
        }

        if var run = calibrating {
            if let cal = run.update(tracks: frame.tracks, nowMs: nowMs, viewSize: viewSize) {
                cursor.calibration = cal
                cursor.reset()
                calibrating = nil
                events.append(.calibrated(cal))
            } else if run.finished {
                calibrating = nil
                events.append(.calibrationFailed)
            } else {
                calibrating = run
            }
            return events
        }

        if cursorMode {
            // Control mode: point to move the Mac's cursor, pinch to click, fist to grab a window.
            events.append(contentsOf: grab.update(tracks: frame.tracks, nowMs: nowMs, viewSize: viewSize, wallDirection: wallDirection)
                .map { GestureEvent.grabWindow($0) })
            events.append(contentsOf: cursor.update(tracks: frame.tracks, nowMs: nowMs, viewSize: viewSize, skip: grab.busyIDs)
                .map { GestureEvent.mouse($0) })
            return events
        }

        // Open-hand index fingertips press buttons and delete handles by holding still on them.
        let fingertips = frame.tracks
            .filter { $0.missingMs == 0 && !$0.pinching && !$0.fourFingerPinching }
            .map { $0.hand.rawJoint(.indexTip) }
        let pressed = dwell.update(targets: targets, fingertips: fingertips, dtMs: dtMs)
        for target in pressed {
            events.append(contentsOf: perform(target.action))
        }

        // Pinches on the X-ray window move or resize it instead of making strings.
        let windowHands = xray.update(tracks: frame.tracks, viewSize: viewSize)
        // Studio mode never touches other windows; a closed fist just doesn't draw strings.
        let fists = Set(frame.tracks.filter { HandShape.isFist($0.hand) }.map(\.id))
        if let d = strings.draft, fists.contains(d.trackID) { strings.cancelDraft() }
        let skip = windowHands.union(fists)
        let stringTracks = skip.isEmpty ? frame.tracks : frame.tracks.filter { !skip.contains($0.id) }
        events.append(contentsOf: strings.update(tracks: stringTracks, nowMs: nowMs))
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
