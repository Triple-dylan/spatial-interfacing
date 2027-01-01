"""Hand-built harp: create, edit, delete, and pluck free-angle strings."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Callable, Optional

from geometry import (
    Point,
    dist,
    dist_to_segment,
    fingertip_crosses_string,
    in_trash_zone,
    midpoint,
    offscreen,
)
from hand_input import INDEX_TIP, MIDDLE_TIP, THUMB_TIP, Hand
from pitch import length_to_note, screen_diagonal


ENDPOINT_HIT = 36.0
MID_HIT = 34.0
NEAR_GLOW = 42.0
MIN_STRING_LEN = 80.0


@dataclass
class HarpString:
    a: Point
    b: Point
    freq: float
    note_name: str
    flash: float = 0.0
    near: bool = False

    @property
    def length(self) -> float:
        return dist(self.a, self.b)

    @property
    def mid(self) -> Point:
        return midpoint(self.a, self.b)

    def retune(self, scale_name: str, screen_size: tuple[float, float]) -> None:
        max_len = screen_diagonal(*screen_size)
        self.freq, self.note_name, _ = length_to_note(
            self.length, min_len=MIN_STRING_LEN, max_len=max_len, scale_name=scale_name
        )


@dataclass
class DraftString:
    a: Point
    b: Point
    mode: str  # "one" | "two"
    hand_ids: tuple[int, ...]
    grab: str = "b"  # which end follows ("b" for one-hand stretch)


@dataclass
class EditSession:
    index: int
    mode: str  # "a" | "b" | "move"
    anchor: Point
    other: Point
    offset_a: Point = (0.0, 0.0)
    offset_b: Point = (0.0, 0.0)
    hand_id: int = 0


@dataclass
class HarpWorld:
    strings: list[HarpString] = field(default_factory=list)
    draft: Optional[DraftString] = None
    edit: Optional[EditSession] = None
    scale_name: str = "pentatonic"
    hint_visible: bool = True
    trash_hot: bool = False
    live_note: str = ""
    last_note: str = ""
    screen_size: tuple[float, float] = (1280, 800)
    on_pluck: Optional[Callable[[float, float], None]] = None

    def cycle_scale(self) -> str:
        from pitch import next_scale

        self.scale_name = next_scale(self.scale_name)
        for s in self.strings:
            s.retune(self.scale_name, self.screen_size)
        return self.scale_name

    def _tune(self, a: Point, b: Point) -> tuple[float, str]:
        freq, name, _ = length_to_note(
            dist(a, b),
            min_len=MIN_STRING_LEN,
            max_len=screen_diagonal(*self.screen_size),
            scale_name=self.scale_name,
        )
        return freq, name

    def _pinch_point(self, hand: Hand) -> Point:
        return midpoint(hand.raw_points[THUMB_TIP], hand.raw_points[INDEX_TIP])

    def update(self, hands: list[Hand]) -> None:
        self.trash_hot = False
        self.live_note = ""
        for s in self.strings:
            s.near = False
            s.flash = max(0.0, s.flash - 0.045)

        pinching = [(i, h) for i, h in enumerate(hands) if h.pinching]
        started = [(i, h) for i, h in enumerate(hands) if h.pinch_started]
        released = [(i, h) for i, h in enumerate(hands) if h.pinch_released]

        # Finish edit / draft on release.
        if self.edit is not None and any(i == self.edit.hand_id for i, _ in released):
            self._commit_edit()
        if self.draft is not None:
            draft_ids = set(self.draft.hand_ids)
            if any(i in draft_ids for i, _ in released) or not draft_ids.issubset({i for i, _ in pinching}):
                # For two-hand: commit when either releases; for one-hand: on release.
                self._commit_draft()

        # Continue edit.
        if self.edit is not None:
            hand = next((h for i, h in pinching if i == self.edit.hand_id), None)
            if hand is None:
                self._commit_edit()
            else:
                self._update_edit(hand)
                return  # editing consumes the gesture

        # Continue draft.
        if self.draft is not None:
            self._update_draft(hands, pinching)
            return

        # Start two-hand create: both just pinched (or both pinching with recent starts).
        if len(pinching) >= 2 and (len(started) >= 1):
            # Prefer when both are pinching and at least one started this frame,
            # and neither is near an existing string endpoint.
            (i0, h0), (i1, h1) = pinching[0], pinching[1]
            p0, p1 = self._pinch_point(h0), self._pinch_point(h1)
            if not self._near_string(p0) and not self._near_string(p1):
                self.draft = DraftString(a=p0, b=p1, mode="two", hand_ids=(i0, i1))
                self._refresh_live(p0, p1)
                return

        # Start one-hand create or edit.
        for i, h in started:
            p = self._pinch_point(h)
            hit = self._hit_string(p)
            if hit is not None:
                idx, mode = hit
                s = self.strings[idx]
                if mode == "move":
                    self.edit = EditSession(
                        index=idx,
                        mode="move",
                        anchor=p,
                        other=s.mid,
                        offset_a=(s.a[0] - p[0], s.a[1] - p[1]),
                        offset_b=(s.b[0] - p[0], s.b[1] - p[1]),
                        hand_id=i,
                    )
                else:
                    other = s.b if mode == "a" else s.a
                    self.edit = EditSession(
                        index=idx, mode=mode, anchor=p, other=other, hand_id=i
                    )
                return
            # Empty space → start a new string anchored here.
            self.draft = DraftString(a=p, b=p, mode="one", hand_ids=(i,), grab="b")
            return

        # Playing: open-hand fingertip crossings.
        self._update_plucks(hands)

    def _near_string(self, p: Point) -> bool:
        return self._hit_string(p) is not None

    def _hit_string(self, p: Point) -> tuple[int, str] | None:
        best: tuple[float, int, str] | None = None
        for idx, s in enumerate(self.strings):
            for mode, pt, thr in (
                ("a", s.a, ENDPOINT_HIT),
                ("b", s.b, ENDPOINT_HIT),
                ("move", s.mid, MID_HIT),
            ):
                d = dist(p, pt)
                if d <= thr and (best is None or d < best[0]):
                    best = (d, idx, mode)
            # Also allow grabbing the body as move.
            d_body = dist_to_segment(p, s.a, s.b)
            if d_body <= MID_HIT * 0.75 and (best is None or d_body < best[0]):
                # Don't override a closer endpoint.
                if best is None or best[2] == "move" or d_body + 8 < best[0]:
                    if best is None or best[2] != "a" and best[2] != "b" or d_body + 12 < best[0]:
                        if best is None or best[2] not in ("a", "b"):
                            best = (d_body, idx, "move")
        if best is None:
            return None
        return best[1], best[2]

    def _update_draft(self, hands: list[Hand], pinching: list[tuple[int, Hand]]) -> None:
        assert self.draft is not None
        d = self.draft
        if d.mode == "two":
            pts = []
            for hid in d.hand_ids:
                hand = next((h for i, h in pinching if i == hid), None)
                if hand is None:
                    self._commit_draft()
                    return
                pts.append(self._pinch_point(hand))
            d.a, d.b = pts[0], pts[1]
        else:
            hid = d.hand_ids[0]
            hand = next((h for i, h in pinching if i == hid), None)
            if hand is None:
                self._commit_draft()
                return
            d.b = self._pinch_point(hand)
        self._refresh_live(d.a, d.b)
        if in_trash_zone(midpoint(d.a, d.b), *self.screen_size):
            self.trash_hot = True

    def _refresh_live(self, a: Point, b: Point) -> None:
        if dist(a, b) < MIN_STRING_LEN * 0.5:
            self.live_note = ""
            return
        _, name = self._tune(a, b)
        self.live_note = name

    def _commit_draft(self) -> None:
        d = self.draft
        self.draft = None
        if d is None:
            return
        mid = midpoint(d.a, d.b)
        if in_trash_zone(mid, *self.screen_size) or offscreen(mid, *self.screen_size):
            return
        if dist(d.a, d.b) < MIN_STRING_LEN * 0.75:
            return
        freq, name = self._tune(d.a, d.b)
        self.strings.append(HarpString(a=d.a, b=d.b, freq=freq, note_name=name))
        self.hint_visible = False
        self.last_note = name

    def _update_edit(self, hand: Hand) -> None:
        assert self.edit is not None
        e = self.edit
        if e.index >= len(self.strings):
            self.edit = None
            return
        s = self.strings[e.index]
        p = self._pinch_point(hand)
        if e.mode == "move":
            s.a = (p[0] + e.offset_a[0], p[1] + e.offset_a[1])
            s.b = (p[0] + e.offset_b[0], p[1] + e.offset_b[1])
        elif e.mode == "a":
            s.a = p
        else:
            s.b = p
        s.retune(self.scale_name, self.screen_size)
        self.live_note = s.note_name
        if in_trash_zone(s.mid, *self.screen_size) or offscreen(s.mid, *self.screen_size) or offscreen(s.a, *self.screen_size) or offscreen(s.b, *self.screen_size):
            self.trash_hot = True

    def _commit_edit(self) -> None:
        e = self.edit
        self.edit = None
        if e is None or e.index >= len(self.strings):
            return
        s = self.strings[e.index]
        if (
            in_trash_zone(s.mid, *self.screen_size)
            or offscreen(s.mid, *self.screen_size)
            or offscreen(s.a, *self.screen_size)
            or offscreen(s.b, *self.screen_size)
        ):
            del self.strings[e.index]
            return
        if s.length < MIN_STRING_LEN * 0.75:
            del self.strings[e.index]
            return
        s.retune(self.scale_name, self.screen_size)
        self.last_note = s.note_name

    def _update_plucks(self, hands: list[Hand]) -> None:
        for hand in hands:
            if hand.pinching:
                continue
            for tip_idx, prev in (
                (INDEX_TIP, hand.prev_index),
                (MIDDLE_TIP, hand.prev_middle),
            ):
                if prev is None:
                    continue
                tip = hand.raw_points[tip_idx]
                speed = dist(prev, tip)
                for s in self.strings:
                    if dist_to_segment(tip, s.a, s.b) < NEAR_GLOW:
                        s.near = True
                    if fingertip_crosses_string(prev, tip, s.a, s.b):
                        velocity = 0.35 + min(1.2, speed / 45.0)
                        if self.on_pluck:
                            self.on_pluck(s.freq, velocity)
                        s.flash = 1.0
                        self.last_note = s.note_name
