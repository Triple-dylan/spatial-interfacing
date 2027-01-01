"""Pure geometry helpers for pluck crossing, grab hit-tests, and trash zones."""

from __future__ import annotations

import math
from typing import Sequence


Point = tuple[float, float]


def dist(a: Point, b: Point) -> float:
    return math.hypot(a[0] - b[0], a[1] - b[1])


def midpoint(a: Point, b: Point) -> Point:
    return ((a[0] + b[0]) * 0.5, (a[1] + b[1]) * 0.5)


def clamp(value: float, lo: float, hi: float) -> float:
    return lo if value < lo else hi if value > hi else value


def point_in_rect(p: Point, rect: tuple[float, float, float, float]) -> bool:
    x, y, w, h = rect
    return x <= p[0] <= x + w and y <= p[1] <= y + h


def expand_rect(rect: tuple[float, float, float, float], pad: float) -> tuple[float, float, float, float]:
    x, y, w, h = rect
    return (x - pad, y - pad, w + 2 * pad, h + 2 * pad)


def normalize_rect(x0: float, y0: float, x1: float, y1: float, min_size: float = 48.0) -> tuple[float, float, float, float]:
    left = min(x0, x1)
    top = min(y0, y1)
    right = max(x0, x1)
    bottom = max(y0, y1)
    w = max(min_size, right - left)
    h = max(min_size, bottom - top)
    return (left, top, w, h)


def segments_intersect(p1: Point, p2: Point, q1: Point, q2: Point) -> bool:
    """True if segment p1-p2 crosses or touches segment q1-q2 (excluding pure endpoint-start)."""

    def orient(a: Point, b: Point, c: Point) -> float:
        return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])

    def on_segment(a: Point, b: Point, c: Point) -> bool:
        return (
            min(a[0], b[0]) - 1e-9 <= c[0] <= max(a[0], b[0]) + 1e-9
            and min(a[1], b[1]) - 1e-9 <= c[1] <= max(a[1], b[1]) + 1e-9
        )

    o1 = orient(p1, p2, q1)
    o2 = orient(p1, p2, q2)
    o3 = orient(q1, q2, p1)
    o4 = orient(q1, q2, p2)

    if (o1 == 0 and on_segment(p1, p2, q1)) or (o2 == 0 and on_segment(p1, p2, q2)):
        return True
    if (o3 == 0 and on_segment(q1, q2, p1)) or (o4 == 0 and on_segment(q1, q2, p2)):
        return True
    return (o1 > 0) != (o2 > 0) and (o3 > 0) != (o4 > 0)


def fingertip_crosses_string(
    prev_tip: Point,
    tip: Point,
    string_a: Point,
    string_b: Point,
) -> bool:
    """Pluck if the fingertip motion segment intersects the string segment."""
    if prev_tip == tip:
        return False
    return segments_intersect(prev_tip, tip, string_a, string_b)


def closest_point_on_segment(p: Point, a: Point, b: Point) -> Point:
    ax, ay = a
    bx, by = b
    abx, aby = bx - ax, by - ay
    denom = abx * abx + aby * aby
    if denom <= 1e-9:
        return a
    t = clamp(((p[0] - ax) * abx + (p[1] - ay) * aby) / denom, 0.0, 1.0)
    return (ax + t * abx, ay + t * aby)


def dist_to_segment(p: Point, a: Point, b: Point) -> float:
    return dist(p, closest_point_on_segment(p, a, b))


def offscreen(p: Point, width: float, height: float, margin: float = 40.0) -> bool:
    return p[0] < -margin or p[1] < -margin or p[0] > width + margin or p[1] > height + margin


def trash_zone_rect(width: float, height: float, size: float = 110.0) -> tuple[float, float, float, float]:
    """Bottom-right trash corner."""
    return (width - size - 18.0, height - size - 18.0, size, size)


def in_trash_zone(p: Point, width: float, height: float, size: float = 110.0) -> bool:
    return point_in_rect(p, trash_zone_rect(width, height, size))


def rect_hits_trash(rect: tuple[float, float, float, float], width: float, height: float) -> bool:
    x, y, w, h = rect
    cx, cy = x + w * 0.5, y + h * 0.5
    return in_trash_zone((cx, cy), width, height) or in_trash_zone((x + w, y + h), width, height)


def hit_corner(
    p: Point,
    rect: tuple[float, float, float, float],
    threshold: float = 28.0,
) -> str | None:
    x, y, w, h = rect
    corners = {
        "nw": (x, y),
        "ne": (x + w, y),
        "sw": (x, y + h),
        "se": (x + w, y + h),
    }
    best = None
    best_d = threshold
    for name, c in corners.items():
        d = dist(p, c)
        if d <= best_d:
            best, best_d = name, d
    return best


def hit_edge(
    p: Point,
    rect: tuple[float, float, float, float],
    threshold: float = 22.0,
) -> str | None:
    x, y, w, h = rect
    if not point_in_rect(p, expand_rect(rect, threshold)):
        return None
    dists = {
        "n": abs(p[1] - y),
        "s": abs(p[1] - (y + h)),
        "w": abs(p[0] - x),
        "e": abs(p[0] - (x + w)),
    }
    # Prefer corners already handled elsewhere; edges only when clearly near one side.
    name = min(dists, key=dists.get)
    if dists[name] <= threshold and point_in_rect(p, expand_rect(rect, threshold)):
        # Ignore if also deep inside.
        if point_in_rect(p, (x + threshold, y + threshold, max(0.0, w - 2 * threshold), max(0.0, h - 2 * threshold))):
            return None
        return name
    return None


def opposite_corner(name: str) -> str:
    return {"nw": "se", "ne": "sw", "sw": "ne", "se": "nw"}[name]


def corner_point(rect: tuple[float, float, float, float], name: str) -> Point:
    x, y, w, h = rect
    return {
        "nw": (x, y),
        "ne": (x + w, y),
        "sw": (x, y + h),
        "se": (x + w, y + h),
    }[name]


def resize_rect_from_corner(
    rect: tuple[float, float, float, float],
    corner: str,
    point: Point,
    min_size: float = 48.0,
) -> tuple[float, float, float, float]:
    x, y, w, h = rect
    fixed = corner_point(rect, opposite_corner(corner))
    return normalize_rect(fixed[0], fixed[1], point[0], point[1], min_size=min_size)


def resize_rect_from_edge(
    rect: tuple[float, float, float, float],
    edge: str,
    point: Point,
    min_size: float = 48.0,
) -> tuple[float, float, float, float]:
    x, y, w, h = rect
    if edge == "n":
        bottom = y + h
        top = min(point[1], bottom - min_size)
        return (x, top, w, bottom - top)
    if edge == "s":
        top = y
        bottom = max(point[1], top + min_size)
        return (x, top, w, bottom - top)
    if edge == "w":
        right = x + w
        left = min(point[0], right - min_size)
        return (left, y, right - left, h)
    if edge == "e":
        left = x
        right = max(point[0], left + min_size)
        return (left, y, right - left, h)
    return rect


def spring_toward(
    current: Sequence[float],
    target: Sequence[float],
    amount: float = 0.35,
) -> list[float]:
    return [c + (t - c) * amount for c, t in zip(current, target)]
