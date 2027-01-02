import Foundation

public struct XRayWindowModel: Equatable, Identifiable, Sendable {
    public var id: Int
    public var rect: CGRectLike
    public var target: CGRectLike?
    public var state: String // idle | hover | grab | drag | resize

    public init(id: Int, rect: CGRectLike, target: CGRectLike? = nil, state: String = "idle") {
        self.id = id
        self.rect = rect
        self.target = target
        self.state = state
    }

    public var center: Vec2 { rect.center }

    public mutating func settle(amount: Double = 0.35, reduceMotion: Bool = false) {
        guard let target else { return }
        if reduceMotion {
            rect = target
            self.target = nil
            return
        }
        rect = Geometry.springToward(current: rect, target: target, amount: amount)
        if abs(rect.x - target.x) < 0.5, abs(rect.y - target.y) < 0.5,
           abs(rect.w - target.w) < 0.5, abs(rect.h - target.h) < 0.5 {
            rect = target
            self.target = nil
        }
    }
}

public struct WindowDraft: Equatable, Sendable {
    public var trackID: Int
    public var center: Vec2
    public var rect: CGRectLike
    public var maxSpread: Double
    public var lastGrowthMs: Double
}

public struct WindowEdit: Equatable, Sendable {
    public enum Mode: String, Sendable { case move, resize }
    public var windowID: Int
    public var mode: Mode
    public var trackID: Int
    public var corner: Geometry.Corner?
    public var edge: Geometry.Edge?
    public var offset: Vec2
    /// Two-hand opposite-corner resize.
    public var trackIDs: [Int]?
    public var corners: [Geometry.Corner]?
    /// When the first pinch started for a pending two-hand join.
    public var joinStartedMs: Double?
}

public struct WindowWorld {
    public var windows: [XRayWindowModel] = []
    public var draft: WindowDraft?
    public var edit: WindowEdit?
    public var trashHot = false
    public var viewSize = Vec2(1280, 800)
    public var reduceMotion = false

    public var minSize: Double = 64
    /// Generous grab zones: hand tracking is never pixel-exact.
    public var cornerHit: Double = 34
    public var edgeHit: Double = 26
    public var lockIdleMs: Double = 300
    public var twoHandJoinMs: Double = 250
    /// Scale so a full finger spread yields a large window.
    public var spreadScale: Double = 2.8
    /// X-ray tool: a one-hand pinch in empty space draws a box from where the
    /// pinch started to where the hand is, committed on release.
    public var drawWithPinch = false
    /// Boxes smaller than this on either side are dropped on release.
    public var minDrawSize: Double = 60

    private var nextWindowID = 1
    private var collector = GestureEventCollector()
    /// Pending first-hand corner grab awaiting a partner within `twoHandJoinMs`.
    private var pendingTwoHand: WindowEdit?
    /// Where a pinch-drawn box started (nil for four-finger drafts).
    private var pinchAnchor: Vec2?
    /// Second hand of a box being pulled out between two pinches.
    public private(set) var pairPartner: Int?
    /// When each hand's current pinch began in empty space.
    private var emptyPinchStarts: [Int: Double] = [:]
    /// Both hands must pinch within this long of each other to start a box.
    public var pairStartMs: Double = 450

    public init(viewSize: Vec2 = Vec2(1280, 800)) {
        self.viewSize = viewSize
    }

    public mutating func update(tracks: [HandTrack], nowMs: Double) -> [GestureEvent] {
        collector.reset()
        // Keep trashHot from the previous drag so releasing over the trash still closes.

        for i in windows.indices {
            if windows[i].state != "drag" && windows[i].state != "resize" && windows[i].state != "grab" {
                windows[i].state = "idle"
            }
            windows[i].settle(reduceMotion: reduceMotion)
        }

        for t in tracks {
            if t.fourFingerStarted { collector.emit(.fourFingerStart(trackID: t.id)) }
            if t.fourFingerEnded { collector.emit(.fourFingerEnd(trackID: t.id)) }
            if t.pinchStarted { collector.emit(.pinchStart(trackID: t.id)) }
            if t.pinchEnded { collector.emit(.pinchEnd(trackID: t.id)) }
        }

        let pinching = Dictionary(uniqueKeysWithValues: tracks.filter(\.pinching).map { ($0.id, $0) })
        let fourFinger = tracks.filter(\.fourFingerPinching)
        for t in tracks where t.pinchStarted && windowContaining(t.hand.pinchPoint) == nil {
            emptyPinchStarts[t.id] = nowMs
        }
        emptyPinchStarts = emptyPinchStarts.filter { pinching[$0.key] != nil }

        // --- Box pulled out between two pinching hands ---
        if let partner = pairPartner, let current = draft {
            let a = pinching[current.trackID]
            let b = pinching[partner]
            if let a, let b {
                var d = current
                let p0 = a.hand.pinchPoint, p1 = b.hand.pinchPoint
                d.rect = Geometry.normalizeRect(x0: p0.x, y0: p0.y, x1: p1.x, y1: p1.y, minSize: 1)
                d.center = d.rect.center
                draft = d
            } else {
                // Either hand let go: place the box if it's big enough.
                pairPartner = nil
                if current.rect.w >= minDrawSize, current.rect.h >= minDrawSize {
                    lockDraft()
                } else {
                    draft = nil
                }
            }
            markHover(tracks)
            return collector.events
        }
        if edit == nil, draft == nil, pinchAnchor == nil {
            let fresh = emptyPinchStarts.sorted { $0.value < $1.value }
            if fresh.count >= 2, abs(fresh[1].value - fresh[0].value) <= pairStartMs,
               let a = pinching[fresh[0].key], let b = pinching[fresh[1].key] {
                let p0 = a.hand.pinchPoint, p1 = b.hand.pinchPoint
                let rect = Geometry.normalizeRect(x0: p0.x, y0: p0.y, x1: p1.x, y1: p1.y, minSize: 1)
                draft = WindowDraft(trackID: a.id, center: rect.center, rect: rect, maxSpread: 0, lastGrowthMs: nowMs)
                pairPartner = b.id
                pendingTwoHand = nil
                emptyPinchStarts.removeAll()
                collector.emit(.windowCreated(id: -1))
                markHover(tracks)
                return collector.events
            }
        }

        // --- Active edit ---
        if var edit {
            // Allow a second hand to join within twoHandJoinMs for opposite-corner stretch
            // (does not require both pinches to start on the same frame).
            if edit.trackIDs == nil,
               let joinStart = edit.joinStartedMs,
               nowMs - joinStart <= twoHandJoinMs {
                for track in tracks where track.pinchStarted && track.id != edit.trackID {
                    let p = track.hand.pinchPoint
                    if windowContaining(p) == edit.windowID,
                       let idx = windows.firstIndex(where: { $0.id == edit.windowID }) {
                        let w = windows[idx]
                        let p0 = pinching[edit.trackID]?.hand.pinchPoint
                            ?? Geometry.cornerPoint(w.rect, edit.corner ?? .nw)
                        let c0 = Geometry.hitCorner(p0, w.rect, threshold: cornerHit * 2)
                            ?? nearestCorner(p0, w.rect)
                        let c1 = Geometry.hitCorner(p, w.rect, threshold: cornerHit * 2)
                            ?? nearestCorner(p, w.rect)
                        if c0 != c1 {
                            edit.trackIDs = [edit.trackID, track.id]
                            edit.corners = [c0, c1]
                            edit.mode = .resize
                            edit.joinStartedMs = nil
                            windows[idx].state = "resize"
                            self.edit = edit
                        }
                    }
                }
            }

            let ids = Set(edit.trackIDs ?? [edit.trackID])
            let stillPinching = ids.filter { pinching[$0] != nil }
            // Peer dropout: if one of two hands leaves but the other remains, keep single-hand edit.
            if let tids = edit.trackIDs, tids.count == 2 {
                if stillPinching.count == 1 {
                    edit.trackID = stillPinching.first!
                    edit.trackIDs = nil
                    edit.corners = nil
                    edit.mode = .move
                    if let t = pinching[edit.trackID],
                       let idx = windows.firstIndex(where: { $0.id == edit.windowID }) {
                        let p = t.hand.pinchPoint
                        edit.offset = Vec2(windows[idx].rect.x - p.x, windows[idx].rect.y - p.y)
                    }
                    self.edit = edit
                } else if stillPinching.isEmpty {
                    // Both gone — but a held track (missingMs) with pinching still true must not reset.
                    let held = tracks.filter { ids.contains($0.id) && $0.pinching }
                    if held.isEmpty {
                        refreshTrashForRelease(edit: edit, tracks: tracks)
                        commitEdit()
                        markHover(tracks)
                        return collector.events
                    }
                }
            } else if pinching[edit.trackID] == nil {
                // Surviving hand: keep grab while the track is still alive (incl. 150 ms hold).
                if let survivor = tracks.first(where: { $0.id == edit.trackID }), survivor.pinching {
                    // Track still held — do not reset.
                } else {
                    refreshTrashForRelease(edit: edit, tracks: tracks)
                    commitEdit()
                    markHover(tracks)
                    return collector.events
                }
            }

            if let current = self.edit {
                updateEdit(current, pinching: pinching, nowMs: nowMs)
            }
            markHover(tracks)
            return collector.events
        }

        // --- Pinch-drawn box (X-ray tool) ---
        if let anchor = pinchAnchor, let current = draft {
            if let track = pinching[current.trackID] {
                let p = track.hand.pinchPoint
                var d = current
                d.rect = Geometry.normalizeRect(x0: anchor.x, y0: anchor.y, x1: p.x, y1: p.y, minSize: 1)
                d.center = d.rect.center
                draft = d
            } else if let held = tracks.first(where: { $0.id == current.trackID }), held.pinching {
                // Briefly lost track that is still pinching: keep drawing.
            } else {
                pinchAnchor = nil
                if current.rect.w >= minDrawSize, current.rect.h >= minDrawSize {
                    lockDraft()
                } else {
                    draft = nil
                }
            }
            markHover(tracks)
            return collector.events
        }

        // --- Four-finger draft ---
        if var draft {
            if let track = fourFinger.first(where: { $0.id == draft.trackID }) {
                let spread = track.fourFingerSpread
                if spread > draft.maxSpread + 0.02 {
                    draft.maxSpread = spread
                    draft.lastGrowthMs = nowMs
                }
                draft.center = GestureClassifier.fourTipCentroid(joints: track.hand.rawJoints)
                draft.rect = windowRect(from: track)
                self.draft = draft
                if nowMs - draft.lastGrowthMs >= lockIdleMs {
                    lockDraft()
                }
            } else if tracks.contains(where: { $0.id == draft.trackID && $0.fourFingerEnded })
                        || tracks.first(where: { $0.id == draft.trackID }) == nil {
                lockDraft()
            }
            markHover(tracks)
            return collector.events
        }

        // Start four-finger create (empty space / not inside window priority handled by caller).
        for track in tracks where track.fourFingerStarted {
            let c = GestureClassifier.fourTipCentroid(joints: track.hand.rawJoints)
            if windowContaining(c) == nil {
                let rect = windowRect(from: track)
                draft = WindowDraft(
                    trackID: track.id,
                    center: c,
                    rect: rect,
                    maxSpread: track.fourFingerSpread,
                    lastGrowthMs: nowMs
                )
                collector.emit(.windowCreated(id: -1)) // draft marker; locked emits real id
                markHover(tracks)
                return collector.events
            }
        }

        // Expire pending two-hand join.
        if let pending = pendingTwoHand,
           nowMs - (pending.joinStartedMs ?? nowMs) > twoHandJoinMs {
            // Promote to single-hand edit.
            self.edit = pending
            pendingTwoHand = nil
            if let idx = windows.firstIndex(where: { $0.id == pending.windowID }) {
                windows[idx].state = pending.mode == .move ? "drag" : "resize"
            }
            collector.emit(.grabStart(kind: .window, id: pending.windowID, trackID: pending.trackID))
        }

        // Two-hand join: second pinch within join window.
        if var pending = pendingTwoHand {
            for track in tracks where track.pinchStarted && track.id != pending.trackID {
                let p = track.hand.pinchPoint
                if windowContaining(p) == pending.windowID {
                    guard let idx = windows.firstIndex(where: { $0.id == pending.windowID }) else { break }
                    let w = windows[idx]
                    let p0 = tracks.first(where: { $0.id == pending.trackID })?.hand.pinchPoint
                        ?? Geometry.cornerPoint(w.rect, pending.corner ?? .nw)
                    let c0 = Geometry.hitCorner(p0, w.rect, threshold: cornerHit * 2)
                        ?? nearestCorner(p0, w.rect)
                    let c1 = Geometry.hitCorner(p, w.rect, threshold: cornerHit * 2)
                        ?? nearestCorner(p, w.rect)
                    if c0 != c1 {
                        pending.trackIDs = [pending.trackID, track.id]
                        pending.corners = [c0, c1]
                        pending.mode = .resize
                        pending.joinStartedMs = nil
                        self.edit = pending
                        pendingTwoHand = nil
                        windows[idx].state = "resize"
                        collector.emit(.grabStart(kind: .window, id: pending.windowID, trackID: pending.trackID))
                        markHover(tracks)
                        return collector.events
                    }
                }
            }
            // Continue waiting — also advance if first hand still pinching inside.
            if pinching[pending.trackID] == nil,
               tracks.first(where: { $0.id == pending.trackID }) == nil {
                pendingTwoHand = nil
            }
        }

        // New pinch starts: hit-test windows first (priority over strings is caller's job,
        // but we only handle window hits here).
        for track in tracks where track.pinchStarted {
            let p = track.hand.pinchPoint
            guard let wid = hitWindow(p),
                  let idx = windows.firstIndex(where: { $0.id == wid }) else { continue }
            let w = windows[idx]
            let corner = Geometry.hitCorner(p, w.rect, threshold: cornerHit)
            let edge = corner == nil ? Geometry.hitEdge(p, w.rect, threshold: edgeHit) : nil
            let pending = WindowEdit(
                windowID: wid,
                mode: (corner != nil || edge != nil) ? .resize : .move,
                trackID: track.id,
                corner: corner,
                edge: edge,
                offset: Vec2(w.rect.x - p.x, w.rect.y - p.y),
                joinStartedMs: nowMs
            )
            // Start join window so a second hand can attach within 250 ms.
            pendingTwoHand = pending
            // Also begin interaction immediately for single-hand responsiveness.
            self.edit = pending
            pendingTwoHand = pending // keep for join
            windows[idx].state = pending.mode == .move ? "drag" : "resize"
            collector.emit(.grabStart(kind: .window, id: wid, trackID: track.id))
            markHover(tracks)
            return collector.events
        }

        // X-ray tool: a pinch in empty space starts drawing a box.
        if drawWithPinch {
            for track in tracks where track.pinchStarted {
                let p = track.hand.pinchPoint
                pinchAnchor = p
                draft = WindowDraft(
                    trackID: track.id,
                    center: p,
                    rect: CGRectLike(x: p.x, y: p.y, w: 1, h: 1),
                    maxSpread: 0,
                    lastGrowthMs: nowMs
                )
                collector.emit(.windowCreated(id: -1))
                markHover(tracks)
                return collector.events
            }
        }

        markHover(tracks)
        return collector.events
    }

    /// Remove one window. Returns true if it existed.
    @discardableResult
    public mutating func deleteWindow(id: Int) -> Bool {
        guard let idx = windows.firstIndex(where: { $0.id == id }) else { return false }
        windows.remove(at: idx)
        if edit?.windowID == id {
            edit = nil
            pendingTwoHand = nil
            trashHot = false
        }
        return true
    }

    /// Remove every window and any box being drawn.
    public mutating func clear() {
        windows.removeAll()
        draft = nil
        pairPartner = nil
        emptyPinchStarts.removeAll()
        edit = nil
        pendingTwoHand = nil
        pinchAnchor = nil
        trashHot = false
    }

    private mutating func windowRect(from track: HandTrack) -> CGRectLike {
        let bounds = GestureClassifier.fourTipBounds(joints: track.hand.rawJoints)
        let c = GestureClassifier.fourTipCentroid(joints: track.hand.rawJoints)
        let w = max(minSize, bounds.w * spreadScale)
        let h = max(minSize, bounds.h * spreadScale)
        return CGRectLike(x: c.x - w * 0.5, y: c.y - h * 0.5, w: w, h: h)
    }

    private mutating func lockDraft() {
        guard let draft else { return }
        self.draft = nil
        let id = nextWindowID
        nextWindowID += 1
        let rect = CGRectLike(
            x: draft.rect.x, y: draft.rect.y,
            w: max(minSize, draft.rect.w), h: max(minSize, draft.rect.h)
        )
        windows.append(XRayWindowModel(id: id, rect: rect))
        collector.emit(.windowLocked(id: id, rect: rect))
    }

    private mutating func updateEdit(
        _ edit: WindowEdit, pinching: [Int: HandTrack], nowMs: Double
    ) {
        guard let idx = windows.firstIndex(where: { $0.id == edit.windowID }) else { return }
        if let tids = edit.trackIDs, let corners = edit.corners, tids.count == 2, corners.count == 2 {
            guard let t0 = pinching[tids[0]], let t1 = pinching[tids[1]] else { return }
            let p0 = t0.hand.pinchPoint
            let p1 = t1.hand.pinchPoint
            windows[idx].rect = Geometry.normalizeRect(
                x0: p0.x, y0: p0.y, x1: p1.x, y1: p1.y, minSize: minSize
            )
            windows[idx].state = "resize"
            trashHot = Geometry.rectHitsTrash(windows[idx].rect, width: viewSize.x, height: viewSize.y)
            return
        }
        guard let track = pinching[edit.trackID] else { return }
        let p = track.hand.pinchPoint
        switch edit.mode {
        case .move:
            windows[idx].rect = CGRectLike(
                x: p.x + edit.offset.x,
                y: p.y + edit.offset.y,
                w: windows[idx].rect.w,
                h: windows[idx].rect.h
            )
            windows[idx].state = "drag"
        case .resize:
            if let corner = edit.corner {
                windows[idx].rect = Geometry.resizeRectFromCorner(
                    windows[idx].rect, corner: corner, point: p, minSize: minSize
                )
            } else if let edge = edit.edge {
                windows[idx].rect = Geometry.resizeRectFromEdge(
                    windows[idx].rect, edge: edge, point: p, minSize: minSize
                )
            }
            windows[idx].state = "resize"
        }
        trashHot = Geometry.inTrashZone(p, width: viewSize.x, height: viewSize.y)
            || Geometry.rectHitsTrash(windows[idx].rect, width: viewSize.x, height: viewSize.y)
        _ = nowMs
    }

    private mutating func refreshTrashForRelease(edit: WindowEdit, tracks: [HandTrack]) {
        if let idx = windows.firstIndex(where: { $0.id == edit.windowID }) {
            trashHot = trashHot || Geometry.rectHitsTrash(
                windows[idx].rect, width: viewSize.x, height: viewSize.y
            )
        }
        if let hand = tracks.first(where: { $0.id == edit.trackID }) {
            trashHot = trashHot || Geometry.inTrashZone(
                hand.hand.pinchPoint, width: viewSize.x, height: viewSize.y
            )
        }
    }

    private mutating func commitEdit() {
        guard let edit else { return }
        if trashHot, let idx = windows.firstIndex(where: { $0.id == edit.windowID }) {
            windows.remove(at: idx)
            collector.emit(.windowDeleted(id: edit.windowID))
        } else if let idx = windows.firstIndex(where: { $0.id == edit.windowID }) {
            windows[idx].state = "idle"
            windows[idx].target = windows[idx].rect
        }
        collector.emit(.grabRelease(kind: .window, id: edit.windowID, trackID: edit.trackID))
        self.edit = nil
        pendingTwoHand = nil
        trashHot = false
    }

    private mutating func markHover(_ tracks: [HandTrack]) {
        for track in tracks {
            let p = track.hand.pinchPoint
            if let wid = windowContaining(p),
               let idx = windows.firstIndex(where: { $0.id == wid }),
               windows[idx].state == "idle" {
                windows[idx].state = "hover"
            }
        }
    }

    public func windowContaining(_ p: Vec2) -> Int? {
        // Topmost last.
        for w in windows.reversed() {
            if Geometry.pointInRect(p, w.rect) { return w.id }
        }
        return nil
    }

    private func hitWindow(_ p: Vec2) -> Int? {
        for w in windows.reversed() {
            if Geometry.pointInRect(p, Geometry.expandRect(w.rect, pad: cornerHit)) {
                return w.id
            }
        }
        return nil
    }

    private func nearestCorner(_ p: Vec2, _ rect: CGRectLike) -> Geometry.Corner {
        var best: Geometry.Corner = .nw
        var bestD = Double.infinity
        for c in Geometry.Corner.allCases {
            let d = Geometry.dist(p, Geometry.cornerPoint(rect, c))
            if d < bestD {
                bestD = d
                best = c
            }
        }
        return best
    }
}
