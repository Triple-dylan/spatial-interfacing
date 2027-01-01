import Foundation

public struct HarpString: Equatable, Identifiable, Sendable {
    public var id: Int
    public var a: Vec2
    public var b: Vec2
    public var freq: Double
    public var noteName: String
    public var flash: Double
    public var near: Bool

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
        freq = note.freq
        noteName = note.name
    }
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

    private var nextStringID = 1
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

    /// Process one fresh hand frame. Returns gesture events (exactly once per edge).
    public mutating func update(tracks: [HandTrack], nowMs: Double) -> [GestureEvent] {
        collector.reset()
        liveNote = ""
        // Keep trashHot from the previous drag frame so a release can still delete.
        // It is refreshed while editing and cleared once the grab ends.
        for i in strings.indices {
            strings[i].near = false
            strings[i].flash = max(0, strings[i].flash - 0.045)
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

    private mutating func pluckOpenTips(tracks: [HandTrack], nowMs: Double) {
        for track in tracks where !track.pinching && !track.fourFingerPinching {
            considerTip(
                track: track,
                tip: .index,
                prev: track.prevIndexTip,
                curr: track.hand.rawJoint(.indexTip),
                nowMs: nowMs
            )
            considerTip(
                track: track,
                tip: .middle,
                prev: track.prevMiddleTip,
                curr: track.hand.rawJoint(.middleTip),
                nowMs: nowMs
            )
        }
        // Near glow
        for track in tracks where !track.pinching {
            let tip = track.hand.rawJoint(.indexTip)
            for i in strings.indices {
                if Geometry.distToSegment(tip, strings[i].a, strings[i].b) < nearGlow {
                    strings[i].near = true
                }
            }
        }
    }

    private mutating func considerTip(
        track: HandTrack, tip: TipKind, prev: Vec2?, curr: Vec2, nowMs: Double
    ) {
        guard let prev else { return }
        for i in strings.indices {
            let s = strings[i]
            guard Geometry.fingertipCrossesString(
                prevTip: prev, tip: curr, stringA: s.a, stringB: s.b
            ) else { continue }
            guard pluckDebounce.shouldPluck(
                trackID: track.id, tip: tip, stringID: s.id, nowMs: nowMs
            ) else { continue }
            strings[i].flash = 1
            collector.emit(.pluck(stringID: s.id, freq: s.freq, trackID: track.id, tip: tip))
        }
    }
}
