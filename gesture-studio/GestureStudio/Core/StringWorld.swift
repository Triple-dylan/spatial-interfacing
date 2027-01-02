import Foundation

public struct HarpString: Equatable, Identifiable, Sendable {
    public var id: Int
    public var a: Vec2
    public var b: Vec2
    public var freq: Double
    public var noteName: String
    public var flash: Double
    public var near: Bool
    /// Visible wave on the string.
    public var vibration = StringVibration()
    /// 1 right after the string's note changes, fading to 0 (brief color pop).
    public var notePop: Double = 0

    public init(
        id: Int,
        a: Vec2,
        b: Vec2,
        freq: Double,
        noteName: String,
        flash: Double = 0,
        near: Bool = false
    ) {
        self.id = id
        self.a = a
        self.b = b
        self.freq = freq
        self.noteName = noteName
        self.flash = flash
        self.near = near
    }

    public var length: Double { Geometry.dist(a, b) }
    public var mid: Vec2 { Geometry.midpoint(a, b) }

    public mutating func retune(scale: ScaleName, viewWidth: Double, viewHeight: Double) {
        let note = PitchMapping.noteForStringLength(
            length, viewWidth: viewWidth, viewHeight: viewHeight, scale: scale
        )
        if note.name != noteName { notePop = 1 }
        freq = note.freq
        noteName = note.name
    }

    /// 0 (low, violet) ... 1 (high, cyan) for the neon color.
    public var colorPosition: Double { StringColor.pitchPosition(freq: freq) }
}

public struct StringDraft: Equatable, Sendable {
    public var a: Vec2
    public var b: Vec2
    public var trackID: Int
}

public struct StringEdit: Equatable, Sendable {
    public enum Mode: String, Sendable { case a, b, move }
    public var stringID: Int
    public var mode: Mode
    public var trackID: Int
    public var offsetA: Vec2
    public var offsetB: Vec2
}

public struct StringWorld {
    public var strings: [HarpString] = []
    public var draft: StringDraft?
    public var edit: StringEdit?
    public var scale: ScaleName = .pentatonic
    public var hintVisible = true
    public var trashHot = false
    public var liveNote = ""
    public var viewSize = Vec2(1280, 800)

    public var endpointHit: Double = 24
    public var midHit: Double = 28
    public var nearGlow: Double = 42
    public var minStringLen: Double = 80

    /// Fingertip within this distance bends the string toward it.
    public var touchReach: Double = 30

    private var nextStringID = 1
    private var lastUpdateMs: Double?
    private var frameDtMs: Double = 33
    private var pluckDebounce = PluckDebounce()
    private var collector = GestureEventCollector()

    public init(viewSize: Vec2 = Vec2(1280, 800)) {
        self.viewSize = viewSize
    }

    public mutating func cycleScale() -> ScaleName {
        scale = PitchMapping.nextScale(scale)
        for i in strings.indices {
            strings[i].retune(scale: scale, viewWidth: viewSize.x, viewHeight: viewSize.y)
        }
        return scale
    }

    public mutating func resize(to size: Vec2) {
        viewSize = size
        for i in strings.indices {
            strings[i].retune(scale: scale, viewWidth: viewSize.x, viewHeight: viewSize.y)
        }
    }

    /// Advance string vibrations and fades. Call every display frame.
    public mutating func stepPhysics(dt: Double) {
        guard dt > 0 else { return }
        for i in strings.indices {
            strings[i].vibration.step(dt: dt, freq: strings[i].freq)
            strings[i].flash = max(0, strings[i].flash - dt * 2.2)
            strings[i].notePop = max(0, strings[i].notePop - dt * 3.0)
        }
    }

    /// Process one fresh hand frame. Returns gesture events (exactly once per edge).
    /// Throw away the string being stretched (the pinch became something else).
    public mutating func cancelDraft() {
        draft = nil
    }

    public mutating func update(tracks: [HandTrack], nowMs: Double) -> [GestureEvent] {
        collector.reset()
        liveNote = ""
        if let last = lastUpdateMs, nowMs > last {
            frameDtMs = Geometry.clamp(nowMs - last, 8, 120)
        }
        lastUpdateMs = nowMs
        // Keep trashHot from the previous drag frame so a release can still delete.
        // It is refreshed while editing and cleared once the grab ends.
        for i in strings.indices {
            strings[i].near = false
        }

        // Emit pinch edges from tracks (keyed by track ID).
        for t in tracks {
            if t.pinchStarted { collector.emit(.pinchStart(trackID: t.id)) }
            if t.pinchEnded { collector.emit(.pinchEnd(trackID: t.id)) }
        }

        let pinching = tracks.filter(\.pinching)
        let started = tracks.filter(\.pinchStarted)
        let ended = tracks.filter(\.pinchEnded)

        if let edit, ended.contains(where: { $0.id == edit.trackID })
            || !pinching.contains(where: { $0.id == edit.trackID }) {
            if let hand = tracks.first(where: { $0.id == edit.trackID }) {
                trashHot = trashHot || Geometry.inTrashZone(
                    hand.hand.pinchPoint, width: viewSize.x, height: viewSize.y
                )
            }
            commitEdit()
        }

        if draft != nil {
            let id = draft!.trackID
            if ended.contains(where: { $0.id == id }) || !pinching.contains(where: { $0.id == id }) {
                commitDraft()
            }
        }

        if let edit {
            if let track = pinching.first(where: { $0.id == edit.trackID }) {
                updateEdit(track)
                pluckOpenTips(tracks: tracks, nowMs: nowMs)
                return collector.events
            } else {
                commitEdit()
            }
        }

        if draft != nil {
            if let track = pinching.first(where: { $0.id == draft!.trackID }) {
                updateDraft(track)
            }
            pluckOpenTips(tracks: tracks, nowMs: nowMs)
            return collector.events
        }

        for track in started {
            // One create/edit gesture at a time. A second hand starting on the
            // same frame must not steal the draft (first started hand wins).
            if draft != nil || edit != nil { break }
            let p = track.hand.pinchPoint
            if let (stringID, mode) = hitString(p) {
                beginEdit(stringID: stringID, mode: mode, track: track, at: p)
            } else if !nearString(p) {
                draft = StringDraft(a: p, b: p, trackID: track.id)
                refreshLive(a: p, b: p)
            }
        }

        pluckOpenTips(tracks: tracks, nowMs: nowMs)
        return collector.events
    }

    /// Remove one string. Returns true if it existed.
    @discardableResult
    public mutating func deleteString(id: Int) -> Bool {
        guard let idx = strings.firstIndex(where: { $0.id == id }) else { return false }
        strings.remove(at: idx)
        if edit?.stringID == id {
            edit = nil
            trashHot = false
        }
        return true
    }

    /// Remove every string and any string being drawn.
    public mutating func clear() {
        strings.removeAll()
        draft = nil
        edit = nil
        trashHot = false
        liveNote = ""
        pluckDebounce.reset()
    }

    private mutating func beginEdit(stringID: Int, mode: StringEdit.Mode, track: HandTrack, at p: Vec2) {
        guard let s = strings.first(where: { $0.id == stringID }) else { return }
        var offsetA = Vec2.zero
        var offsetB = Vec2.zero
        if mode == .move {
            offsetA = s.a - p
            offsetB = s.b - p
        }
        edit = StringEdit(stringID: stringID, mode: mode, trackID: track.id, offsetA: offsetA, offsetB: offsetB)
        collector.emit(.grabStart(kind: .string, id: stringID, trackID: track.id))
    }

    private mutating func updateDraft(_ track: HandTrack) {
        guard var d = draft else { return }
        d.b = track.hand.pinchPoint
        draft = d
        refreshLive(a: d.a, b: d.b)
    }

    private mutating func commitDraft() {
        guard let d = draft else { return }
        draft = nil
        let len = Geometry.dist(d.a, d.b)
        guard len >= minStringLen else { return }
        let note = PitchMapping.noteForStringLength(
            len, viewWidth: viewSize.x, viewHeight: viewSize.y, scale: scale
        )
        let id = nextStringID
        nextStringID += 1
        strings.append(HarpString(id: id, a: d.a, b: d.b, freq: note.freq, noteName: note.name))
        hintVisible = false
        liveNote = note.name
        collector.emit(.stringCreated(id: id, length: len, note: note.name))
        collector.emit(.stringCommitted(id: id, length: len, note: note.name))
    }

    private mutating func updateEdit(_ track: HandTrack) {
        guard let edit else { return }
        guard let idx = strings.firstIndex(where: { $0.id == edit.stringID }) else { return }
        let p = track.hand.pinchPoint
        switch edit.mode {
        case .a:
            strings[idx].a = p
        case .b:
            strings[idx].b = p
        case .move:
            strings[idx].a = p + edit.offsetA
            strings[idx].b = p + edit.offsetB
        }
        strings[idx].retune(scale: scale, viewWidth: viewSize.x, viewHeight: viewSize.y)
        liveNote = strings[idx].noteName
        trashHot = Geometry.inTrashZone(p, width: viewSize.x, height: viewSize.y)
    }

    private mutating func commitEdit() {
        guard let edit else { return }
        let trackID = edit.trackID
        let stringID = edit.stringID
        if trashHot, let idx = strings.firstIndex(where: { $0.id == stringID }) {
            strings.remove(at: idx)
            collector.emit(.stringDeleted(id: stringID))
        }
        collector.emit(.grabRelease(kind: .string, id: stringID, trackID: trackID))
        self.edit = nil
        trashHot = false
    }

    private mutating func refreshLive(a: Vec2, b: Vec2) {
        let note = PitchMapping.noteForStringLength(
            Geometry.dist(a, b), viewWidth: viewSize.x, viewHeight: viewSize.y, scale: scale
        )
        liveNote = note.name
    }

    private func nearString(_ p: Vec2) -> Bool {
        strings.contains { Geometry.distToSegment(p, $0.a, $0.b) < endpointHit }
    }

    private func hitString(_ p: Vec2) -> (Int, StringEdit.Mode)? {
        var best: (Int, StringEdit.Mode, Double)?
        for s in strings {
            let da = Geometry.dist(p, s.a)
            let db = Geometry.dist(p, s.b)
            let dm = Geometry.dist(p, s.mid)
            if da <= endpointHit, best == nil || da < best!.2 {
                best = (s.id, .a, da)
            }
            if db <= endpointHit, best == nil || db < best!.2 {
                best = (s.id, .b, db)
            }
            if dm <= midHit, best == nil || dm < best!.2 {
                best = (s.id, .move, dm)
            }
        }
        return best.map { ($0.0, $0.1) }
    }

    private static func tipJoints(_ track: HandTrack) -> [(TipKind, Vec2?, Vec2)] {
        [
            (.index, track.prevIndexTip, track.hand.rawJoint(.indexTip)),
            (.middle, track.prevMiddleTip, track.hand.rawJoint(.middleTip)),
            (.ring, track.prevRingTip, track.hand.rawJoint(.ringTip)),
            (.little, track.prevLittleTip, track.hand.rawJoint(.littleTip)),
        ]
    }

    private mutating func pluckOpenTips(tracks: [HandTrack], nowMs: Double) {
        for track in tracks where !track.pinching && !track.fourFingerPinching {
            for (tip, prev, curr) in Self.tipJoints(track) {
                considerTip(track: track, tip: tip, prev: prev, curr: curr, nowMs: nowMs)
            }
        }
        // Glow when close, and bend toward a fingertip resting against the string.
        for track in tracks where !track.pinching && !track.fourFingerPinching {
            for (_, _, tip) in Self.tipJoints(track) {
                for i in strings.indices {
                    let s = strings[i]
                    let dist = Geometry.distToSegment(tip, s.a, s.b)
                    if dist < nearGlow {
                        strings[i].near = true
                    }
                    let t = Geometry.projectionFraction(tip, s.a, s.b)
                    if dist < touchReach, t > 0.05, t < 0.95 {
                        let side = Geometry.signedDistanceToLine(tip, s.a, s.b)
                        strings[i].vibration.push(at: t, offset: side * 0.7)
                    }
                }
            }
        }
    }

    private mutating func considerTip(
        track: HandTrack, tip: TipKind, prev: Vec2?, curr: Vec2, nowMs: Double
    ) {
        guard let prev, prev != curr else { return }
        for i in strings.indices {
            let s = strings[i]
            guard let along = Geometry.crossingFraction(prev, curr, s.a, s.b) else { continue }
            guard pluckDebounce.shouldPluck(
                trackID: track.id, tip: tip, stringID: s.id, nowMs: nowMs
            ) else { continue }
            // Speed across the string (points per second) sets how hard it's hit.
            let len = max(s.length, 1e-6)
            let normal = Vec2(-(s.b.y - s.a.y) / len, (s.b.x - s.a.x) / len)
            let move = curr - prev
            let across = move.x * normal.x + move.y * normal.y
            let speed = abs(across) / (frameDtMs / 1000)
            let velocity = Geometry.clamp(speed / 1400, 0.2, 1)
            // The string is dragged the way the finger moved, then snaps back.
            let offset = (across >= 0 ? 1 : -1) * (10 + 36 * velocity)
            strings[i].vibration.pluck(at: along, offset: offset)
            strings[i].flash = 1
            collector.emit(.pluck(
                stringID: s.id, freq: s.freq, trackID: track.id, tip: tip, velocity: velocity
            ))
        }
    }
}
