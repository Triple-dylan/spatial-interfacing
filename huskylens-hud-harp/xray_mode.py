"""X-ray windows: populate, move, reshape by hand to any aspect ratio."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Optional

from geometry import (
    Point,
    corner_point,
    dist,
    hit_corner,
    hit_edge,
    in_trash_zone,
    midpoint,
    normalize_rect,
    offscreen,
    point_in_rect,
    rect_hits_trash,
    resize_rect_from_corner,
    resize_rect_from_edge,
    spring_toward,
)
from hand_input import INDEX_TIP, THUMB_TIP, Hand

MIN_SIZE = 64.0
CORNER_HIT = 30.0
EDGE_HIT = 24.0


@dataclass
class XRayWindow:
    rect: tuple[float, float, float, float]  # x, y, w, h
    target: tuple[float, float, float, float] | None = None
    state: str = "idle"  # idle | hover | grab | drag | resize

    @property
    def center(self) -> Point:
        x, y, w, h = self.rect
        return (x + w * 0.5, y + h * 0.5)

    def settle(self, amount: float = 0.35) -> None:
        if self.target is None:
            return
        nxt = spring_toward(self.rect, self.target, amount)
        self.rect = (nxt[0], nxt[1], nxt[2], nxt[3])
        if all(abs(a - b) < 0.5 for a, b in zip(self.rect, self.target)):
            self.rect = self.target
            self.target = None


@dataclass
class WindowDraft:
    a: Point
    b: Point
    mode: str  # "one" | "two"
    hand_ids: tuple[int, ...]


@dataclass
class WindowEdit:
    index: int
    mode: str  # "move" | "resize"
    hand_id: int
    corner: str | None = None
    edge: str | None = None
    offset: Point = (0.0, 0.0)
    # two-hand opposite-corner resize
    hand_ids: tuple[int, ...] | None = None
    corners: tuple[str, str] | None = None


@dataclass
class XRayWorld:
    windows: list[XRayWindow] = field(default_factory=list)
    draft: Optional[WindowDraft] = None
    edit: Optional[WindowEdit] = None
    trash_hot: bool = False
    screen_size: tuple[float, float] = (1280, 800)

    def _pinch_point(self, hand: Hand) -> Point:
        return midpoint(hand.raw_points[THUMB_TIP], hand.raw_points[INDEX_TIP])

    def update(self, hands: list[Hand]) -> None:
        self.trash_hot = False
        for w in self.windows:
            if w.state not in ("drag", "resize", "grab"):
                w.state = "idle"
            w.settle()

        pinching = [(i, h) for i, h in enumerate(hands) if h.pinching]
        started = [(i, h) for i, h in enumerate(hands) if h.pinch_started]
        released = [(i, h) for i, h in enumerate(hands) if h.pinch_released]

        if self.edit is not None:
            ids = set(self.edit.hand_ids or (self.edit.hand_id,))
            if any(i in ids for i, _ in released) or not ids.issubset({i for i, _ in pinching}):
                self._commit_edit()
            else:
                self._update_edit(pinching)
                self._mark_hover(hands)
                return

        if self.draft is not None:
            ids = set(self.draft.hand_ids)
            if any(i in ids for i, _ in released) or not ids.issubset({i for i, _ in pinching}):
                self._commit_draft()
            else:
                self._update_draft(pinching)
            self._mark_hover(hands)
            return

        # Two-hand populate or two-hand opposite-corner resize.
        if len(pinching) >= 2 and started:
            (i0, h0), (i1, h1) = pinching[0], pinching[1]
            p0, p1 = self._pinch_point(h0), self._pinch_point(h1)
            win_idx = self._window_containing(p0)
            win_idx_b = self._window_containing(p1)
            if win_idx is not None and win_idx == win_idx_b:
                # Opposite corners stretch/squash.
                w = self.windows[win_idx]
                c0 = hit_corner(p0, w.rect, CORNER_HIT * 2) or self._nearest_corner(p0, w.rect)
                c1 = hit_corner(p1, w.rect, CORNER_HIT * 2) or self._nearest_corner(p1, w.rect)
                if c0 != c1:
                    self.edit = WindowEdit(
                        index=win_idx,
                        mode="resize",
                        hand_id=i0,
                        hand_ids=(i0, i1),
                        corners=(c0, c1),
                    )
                    w.state = "resize"
                    return
            if win_idx is None and win_idx_b is None:
                self.draft = WindowDraft(a=p0, b=p1, mode="two", hand_ids=(i0, i1))
                return

        for i, h in started:
            p = self._pinch_point(h)
            idx = self._hit_window(p)
            if idx is not None:
                w = self.windows[idx]
                corner = hit_corner(p, w.rect, CORNER_HIT)
                edge = None if corner else hit_edge(p, w.rect, EDGE_HIT)
                if corner or edge:
                    self.edit = WindowEdit(
                        index=idx,
                        mode="resize",
                        hand_id=i,
                        corner=corner,
                        edge=edge,
                    )
                    w.state = "resize"
                else:
                    x, y, _, _ = w.rect
                    self.edit = WindowEdit(
                        index=idx,
                        mode="move",
                        hand_id=i,
                        offset=(x - p[0], y - p[1]),
                    )
                    w.state = "drag"
                return
            # Empty space — one-hand populate.
            self.draft = WindowDraft(a=p, b=p, mode="one", hand_ids=(i,))
            return

        self._mark_hover(hands)

    def _mark_hover(self, hands: list[Hand]) -> None:
        tips = []
        for h in hands:
            tips.append(self._pinch_point(h) if h.pinching else h.raw_points[INDEX_TIP])
        for w in self.windows:
            if w.state in ("drag", "resize", "grab"):
                continue
            w.state = "idle"
            for t in tips:
                if point_in_rect(t, w.rect) or hit_corner(t, w.rect, CORNER_HIT) or hit_edge(t, w.rect, EDGE_HIT):
                    w.state = "hover"
                    break

    def _window_containing(self, p: Point) -> int | None:
        for i in range(len(self.windows) - 1, -1, -1):
            if point_in_rect(p, self.windows[i].rect):
                return i
        return None

    def _hit_window(self, p: Point) -> int | None:
        for i in range(len(self.windows) - 1, -1, -1):
            w = self.windows[i]
            if point_in_rect(p, w.rect) or hit_corner(p, w.rect, CORNER_HIT) or hit_edge(p, w.rect, EDGE_HIT):
                return i
        return None

    @staticmethod
    def _nearest_corner(p: Point, rect: tuple[float, float, float, float]) -> str:
        names = ("nw", "ne", "sw", "se")
        return min(names, key=lambda n: dist(p, corner_point(rect, n)))

    def _update_draft(self, pinching: list[tuple[int, Hand]]) -> None:
        assert self.draft is not None
        d = self.draft
        pts = []
        for hid in d.hand_ids:
            hand = next((h for i, h in pinching if i == hid), None)
            if hand is None:
                self._commit_draft()
                return
            pts.append(self._pinch_point(hand))
        if d.mode == "two":
            d.a, d.b = pts[0], pts[1]
        else:
            d.b = pts[0]
        mid = midpoint(d.a, d.b)
        if in_trash_zone(mid, *self.screen_size):
            self.trash_hot = True

    def _commit_draft(self) -> None:
        d = self.draft
        self.draft = None
        if d is None:
            return
        rect = normalize_rect(d.a[0], d.a[1], d.b[0], d.b[1], min_size=MIN_SIZE)
        if rect[2] < MIN_SIZE * 0.9 or rect[3] < MIN_SIZE * 0.9:
            return
        if rect_hits_trash(rect, *self.screen_size):
            return
        self.windows.append(XRayWindow(rect=rect, state="idle"))

    def _update_edit(self, pinching: list[tuple[int, Hand]]) -> None:
        assert self.edit is not None
        e = self.edit
        if e.index >= len(self.windows):
            self.edit = None
            return
        w = self.windows[e.index]
        if e.hand_ids and e.corners and len(e.hand_ids) == 2:
            pts = []
            for hid in e.hand_ids:
                hand = next((h for i, h in pinching if i == hid), None)
                if hand is None:
                    self._commit_edit()
                    return
                pts.append(self._pinch_point(hand))
            # Reconstruct rect from the two dragged corners.
            (x0, y0), (x1, y1) = pts
            w.rect = normalize_rect(x0, y0, x1, y1, min_size=MIN_SIZE)
            w.state = "resize"
        else:
            hand = next((h for i, h in pinching if i == e.hand_id), None)
            if hand is None:
                self._commit_edit()
                return
            p = self._pinch_point(hand)
            if e.mode == "move":
                x = p[0] + e.offset[0]
                y = p[1] + e.offset[1]
                w.rect = (x, y, w.rect[2], w.rect[3])
                w.state = "drag"
            else:
                if e.corner:
                    w.rect = resize_rect_from_corner(w.rect, e.corner, p, min_size=MIN_SIZE)
                elif e.edge:
                    w.rect = resize_rect_from_edge(w.rect, e.edge, p, min_size=MIN_SIZE)
                w.state = "resize"
        if rect_hits_trash(w.rect, *self.screen_size) or offscreen(w.center, *self.screen_size):
            self.trash_hot = True

    def _commit_edit(self) -> None:
        e = self.edit
        self.edit = None
        if e is None or e.index >= len(self.windows):
            return
        w = self.windows[e.index]
        if rect_hits_trash(w.rect, *self.screen_size) or offscreen(w.center, *self.screen_size):
            del self.windows[e.index]
            return
        # Short spring settle to the final hand rect (already applied); nudge target = current.
        w.target = w.rect
        w.state = "idle"
