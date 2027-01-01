"""One-euro smoothing and pinch hysteresis. Pinch commits are never delayed."""

from __future__ import annotations

import math
from dataclasses import dataclass, field

from geometry import Point, dist


PINCH_ON = 0.32
PINCH_OFF = 0.45


def pinch_ratio(points: list[Point]) -> float:
    """Thumb tip (4) to index tip (8), normalized by wrist(0)→middle MCP(9)."""
    scale = max(1.0, dist(points[0], points[9]))
    return dist(points[4], points[8]) / scale


def update_pinch(was_pinching: bool, ratio: float, on: float = PINCH_ON, off: float = PINCH_OFF) -> bool:
    if was_pinching:
        return ratio < off
    return ratio < on


def pinch_fill(ratio: float, on: float = PINCH_ON, off: float = PINCH_OFF) -> float:
    """0 = open, 1 = fully pinched. Used for the ring indicator."""
    if ratio <= on:
        return 1.0
    if ratio >= off:
        return 0.0
    return 1.0 - (ratio - on) / (off - on)


class OneEuroFilter:
    """Casiez et al. one-euro filter for a scalar signal."""

    def __init__(self, min_cutoff: float = 1.5, beta: float = 0.007, d_cutoff: float = 1.0):
        self.min_cutoff = min_cutoff
        self.beta = beta
        self.d_cutoff = d_cutoff
        self._x_prev = None
        self._dx_prev = 0.0
        self._t_prev = None

    @staticmethod
    def _alpha(cutoff: float, dt: float) -> float:
        tau = 1.0 / (2.0 * math.pi * max(cutoff, 1e-6))
        return 1.0 / (1.0 + tau / max(dt, 1e-6))

    def reset(self) -> None:
        self._x_prev = None
        self._dx_prev = 0.0
        self._t_prev = None

    def filter(self, x: float, t: float) -> float:
        if self._x_prev is None or self._t_prev is None:
            self._x_prev = x
            self._t_prev = t
            self._dx_prev = 0.0
            return x
        dt = max(1e-6, t - self._t_prev)
        dx = (x - self._x_prev) / dt
        ad = self._alpha(self.d_cutoff, dt)
        dx_hat = ad * dx + (1.0 - ad) * self._dx_prev
        cutoff = self.min_cutoff + self.beta * abs(dx_hat)
        a = self._alpha(cutoff, dt)
        x_hat = a * x + (1.0 - a) * self._x_prev
        self._x_prev = x_hat
        self._dx_prev = dx_hat
        self._t_prev = t
        return x_hat


@dataclass
class PointSmoother:
    filters: list[tuple[OneEuroFilter, OneEuroFilter]] = field(default_factory=list)

    def __post_init__(self) -> None:
        if not self.filters:
            self.filters = [(OneEuroFilter(), OneEuroFilter()) for _ in range(21)]

    def reset(self) -> None:
        for fx, fy in self.filters:
            fx.reset()
            fy.reset()

    def smooth(self, points: list[Point], t: float) -> list[Point]:
        if len(points) != 21:
            return points
        out: list[Point] = []
        for i, (x, y) in enumerate(points):
            fx, fy = self.filters[i]
            out.append((fx.filter(x, t), fy.filter(y, t)))
        return out


@dataclass
class PinchTracker:
    """Per-hand pinch state with immediate hysteresis (no smoothing delay)."""

    pinching: bool = False
    fill: float = 0.0  # visual ring fill, eases toward target within ~100 ms
    on: float = PINCH_ON
    off: float = PINCH_OFF

    def update(self, points: list[Point], dt: float) -> tuple[bool, bool, bool, float]:
        """Return (pinching, pinch_started, pinch_released, fill)."""
        ratio = pinch_ratio(points)
        new_state = update_pinch(self.pinching, ratio, self.on, self.off)
        started = new_state and not self.pinching
        released = (not new_state) and self.pinching
        self.pinching = new_state
        target = pinch_fill(ratio, self.on, self.off)
        # ~100 ms settle: alpha ≈ 1 - e^(-dt/0.1)
        alpha = 1.0 - math.exp(-max(dt, 1e-3) / 0.10)
        self.fill = self.fill + (target - self.fill) * alpha
        if started:
            self.fill = max(self.fill, 0.85)
        return self.pinching, started, released, self.fill
