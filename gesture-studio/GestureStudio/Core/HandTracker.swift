import Foundation

/// Assigns persistent track IDs across frames. Never key by Vision result array index.
public struct HandTracker {
    public var matchGate: Double
    public var holdMs: Double
    public private(set) var tracks: [HandTrack] = []
    public private(set) var nextID: Int = 1

    private var pinchState: [Int: PinchTracker] = [:]
    private var smoothers: [Int: PointSmoother] = [:]
    /// Per-track hand velocity (points per second) for coasting through dropouts.
    private var velocities: [Int: Vec2] = [:]

    /// Keep a hand alive this long after the tracker loses it, coasting on its
    /// last motion, so a dropped frame or two doesn't end a grab or a string.
    public init(matchGate: Double = 200, holdMs: Double = 350) {
        self.matchGate = matchGate
        self.holdMs = holdMs
    }

    public mutating func reset() {
        tracks = []
        nextID = 1
        pinchState = [:]
        smoothers = [:]
        velocities = [:]
    }

    /// Update with newly observed hands (view coordinates). `dt` in seconds.
    public mutating func update(
        observations: [ObservedHand],
        sequence: UInt64,
        timestamp: TimeInterval,
        dt: Double
    ) -> [HandTrack] {
        // Build cost matrix: existing track × observation.
        var assignment: [Int: Int] = [:] // trackIndex → obsIndex
        var usedObs = Set<Int>()

        var candidates: [(cost: Double, ti: Int, oi: Int)] = []
        for (ti, track) in tracks.enumerated() {
            for (oi, obs) in observations.enumerated() {
                // Prefer exact HuskyLens device-hand id when both sides have one.
                if let tid = track.hand.deviceHandID, let oid = obs.deviceHandID, tid == oid {
                    candidates.append((0, ti, oi))
                    continue
                }
                let wristD = Geometry.dist(track.hand.wrist, obs.wrist)
                let centD = Geometry.dist(track.hand.centroid, obs.centroid)
                var cost = min(wristD, centD)
                if cost > matchGate { continue }
                // Chirality tiebreak: mismatch adds a small penalty (still within gate).
                if track.hand.chirality != .unknown,
                   obs.chirality != .unknown,
                   track.hand.chirality != obs.chirality {
                    cost += matchGate * 0.15
                }
                candidates.append((cost, ti, oi))
            }
        }
        candidates.sort { $0.cost < $1.cost }
        var usedTracks = Set<Int>()
        for c in candidates {
            if usedTracks.contains(c.ti) || usedObs.contains(c.oi) { continue }
            if c.cost > matchGate { continue }
            assignment[c.ti] = c.oi
            usedTracks.insert(c.ti)
            usedObs.insert(c.oi)
        }

        var nextTracks: [HandTrack] = []
        let dtMs = dt * 1000

        for (ti, var track) in tracks.enumerated() {
            if let oi = assignment[ti] {
                let obs = observations[oi]
                applyObservation(&track, obs: obs, sequence: sequence, timestamp: timestamp, dt: dt)
                track.missingMs = 0
                nextTracks.append(track)
            } else {
                track.missingMs += dtMs
                // Coast: keep moving the way the hand was moving, slowing down.
                if let v = velocities[track.id] {
                    let decay = max(0, 1 - track.missingMs / holdMs)
                    let step = v * (dt * decay)
                    track.hand.joints = track.hand.joints.map { $0 + step }
                    track.hand.rawJoints = track.hand.rawJoints.map { $0 + step }
                }
                // Clear edge flags while held; keep pinch/grab state.
                track.pinchStarted = false
                track.pinchEnded = false
                track.fourFingerStarted = false
                track.fourFingerEnded = false
                if track.missingMs <= holdMs {
                    nextTracks.append(track)
                } else {
                    pinchState[track.id] = nil
                    smoothers[track.id] = nil
                    velocities[track.id] = nil
                }
            }
        }

        for (oi, obs) in observations.enumerated() where !usedObs.contains(oi) {
            let id = nextID
            nextID += 1
            pinchState[id] = PinchTracker()
            smoothers[id] = PointSmoother()
            var track = HandTrack(id: id, hand: obs, lastSeenSequence: sequence)
            applyObservation(&track, obs: obs, sequence: sequence, timestamp: timestamp, dt: dt)
            nextTracks.append(track)
        }

        tracks = nextTracks
        return tracks
    }

    private mutating func applyObservation(
        _ track: inout HandTrack,
        obs: ObservedHand,
        sequence: UInt64,
        timestamp: TimeInterval,
        dt: Double
    ) {
        let smoother = smoothers[track.id] ?? PointSmoother()
        smoothers[track.id] = smoother
        // The filter needs real, steadily increasing time. (It used to get
        // sequence × this frame's dt, which jumps backward whenever frame
        // timing varies and made the smoothing freeze or lurch.)
        let smoothed = smoother.smooth(obs.rawJoints, t: timestamp)

        if track.lastSeenSequence != sequence, dt > 0 {
            let moved = obs.centroid - track.hand.centroid
            let v = moved * (1 / max(dt, 1.0 / 120.0))
            let old = velocities[track.id] ?? v
            velocities[track.id] = old * 0.5 + v * 0.5
        }

        track.prevIndexTip = track.hand.rawJoint(.indexTip)
        track.prevMiddleTip = track.hand.rawJoint(.middleTip)
        track.prevRingTip = track.hand.rawJoint(.ringTip)
        track.prevLittleTip = track.hand.rawJoint(.littleTip)

        var updated = obs
        updated.joints = smoothed
        track.hand = updated
        track.lastSeenSequence = sequence

        var pinch = pinchState[track.id] ?? PinchTracker()
        let result = pinch.update(rawJoints: obs.rawJoints, dt: dt)
        pinchState[track.id] = pinch

        track.pinching = result.pinching
        track.pinchStarted = result.started
        track.pinchEnded = result.ended
        track.pinchFill = result.fill
        track.fourFingerPinching = result.fourFinger
        track.fourFingerStarted = result.fourStarted
        track.fourFingerEnded = result.fourEnded
        track.fourFingerSpread = result.spread
    }
}
