#!/usr/bin/env python3
"""
HuskyLens HUD Harp — webcam hand gestures.

Stand in front of the MacBook. Build harp strings by pinching and stretching.
Populate X-ray windows and reshape them by hand. The camera feed is the stage;
skeletons appear only inside X-ray windows.

Input sources:
  --source webcam     MacBook camera + MediaPipe Hand Landmarker (default)
  --source husky      HuskyLens 2 via USB-to-TTL
  --source mouse      developer fallback (cursor + button = pinch)
  --source synthetic  scripted hands for headless smoke tests

Examples:
  python3 main.py
  python3 main.py --windowed
  python3 main.py --source mouse --windowed
  python3 main.py --source husky --port /dev/cu.usbserial-XXXX

Keys: 1 = harp, 2 = X-ray, M = mirror, S = scale, Esc/Q = quit.
"""

from __future__ import annotations

import argparse
import os
import sys
import time

import numpy as np
import pygame

from audio import PluckSynth
from geometry import midpoint, trash_zone_rect
from hand_input import (
    INDEX_TIP,
    THUMB_TIP,
    Hand,
    SyntheticSource,
    make_source,
)
from harp_mode import HarpWorld
from pitch import all_scale_frequencies
from xray_mode import XRayWorld

# MediaPipe-style 21-keypoint hand topology.
HAND_BONES = [
    (0, 1), (1, 2), (2, 3), (3, 4),
    (0, 5), (5, 6), (6, 7), (7, 8),
    (5, 9), (9, 10), (10, 11), (11, 12),
    (9, 13), (13, 14), (14, 15), (15, 16),
    (13, 17), (17, 18), (18, 19), (19, 20),
    (0, 17),
]

CYAN = (80, 220, 255)
MAGENTA = (255, 90, 200)
AMBER = (255, 190, 80)
WHITE = (240, 245, 255)
DIM = (160, 170, 185)
TRASH = (255, 110, 110)
BONE = (140, 255, 210)


class App:
    def __init__(self, source, *, fullscreen: bool = True, mirror: bool = True):
        # Small mixer buffer — aim for snappy plucks (<30 ms input→sound budget).
        pygame.mixer.pre_init(44100, -16, 2, 256)
        pygame.init()
        pygame.mixer.init(frequency=44100, size=-16, channels=2, buffer=256)
        flags = pygame.FULLSCREEN if fullscreen else 0
        if fullscreen:
            info = pygame.display.Info()
            size = (info.current_w or 1280, info.current_h or 800)
        else:
            size = (1280, 800)
        self.screen = pygame.display.set_mode(size, flags)
        self.screen_w, self.screen_h = self.screen.get_size()
        pygame.display.set_caption("Spatial Harp / X-ray")
        self.clock = pygame.time.Clock()
        self.font = pygame.font.SysFont("menlo,monaco,consolas,monospace", 18)
        self.small = pygame.font.SysFont("menlo,monaco,consolas,monospace", 15)
        self.big = pygame.font.SysFont("menlo,monaco,consolas,monospace", 28, bold=True)

        self.source = source
        self.mirror = mirror
        self.mode = "harp"
        self.synth = PluckSynth()
        self.synth.precompute(all_scale_frequencies())

        self.harp = HarpWorld(screen_size=(self.screen_w, self.screen_h))
        self.harp.on_pluck = self.synth.pluck
        self.xray = XRayWorld(screen_size=(self.screen_w, self.screen_h))

        self._cam_surface: pygame.Surface | None = None
        self._running = True

    # -- frame helpers -----------------------------------------------------
    def _blit_camera(self, frame_bgr: np.ndarray | None) -> None:
        """Full-brightness mirrored camera (or placeholder) as the whole stage."""
        if frame_bgr is None:
            self.screen.fill((18, 20, 28))
            return
        # OpenCV BGR → RGB surface, scaled to cover the screen.
        rgb = np.ascontiguousarray(frame_bgr[:, :, ::-1])
        h, w = rgb.shape[:2]
        # swapaxes: pygame surfarray wants (w, h, 3)
        surf = pygame.surfarray.make_surface(np.transpose(rgb, (1, 0, 2)))
        # Cover (center-crop) so the live view is edge-to-edge.
        scale = max(self.screen_w / w, self.screen_h / h)
        nw, nh = int(w * scale), int(h * scale)
        surf = pygame.transform.smoothscale(surf, (nw, nh))
        x = (self.screen_w - nw) // 2
        y = (self.screen_h - nh) // 2
        self.screen.blit(surf, (x, y))
        self._cam_surface = surf
        self._cam_offset = (x, y)

    def _xray_content(self, frame_bgr: np.ndarray | None, rect, hands: list[Hand]) -> None:
        """Inverted / edge-filtered cyan camera + bright skeletons, clipped."""
        import cv2

        x, y, w, h = [int(v) for v in rect]
        if w < 4 or h < 4:
            return
        clip = pygame.Rect(x, y, w, h)
        panel = pygame.Surface((w, h), pygame.SRCALPHA)

        if frame_bgr is not None:
            rgb = frame_bgr[:, :, ::-1].copy()
            # Edge-emphasised "x-ray": Canny on a lightly inverted luma, cyan tint.
            gray = cv2.cvtColor(frame_bgr, cv2.COLOR_BGR2GRAY)
            inv = 255 - gray
            edges = cv2.Canny(inv, 60, 140)
            base = cv2.cvtColor(inv, cv2.COLOR_GRAY2RGB)
            base = (base.astype(np.float32) * 0.35).astype(np.uint8)
            base[:, :, 1] = np.clip(base[:, :, 1].astype(np.int16) + edges // 2, 0, 255).astype(np.uint8)
            base[:, :, 2] = np.clip(base[:, :, 2].astype(np.int16) + edges, 0, 255).astype(np.uint8)
            fh, fw = base.shape[:2]
            scale = max(w / fw, h / fh)
            nw, nh = int(fw * scale), int(fh * scale)
            scaled = cv2.resize(base, (nw, nh), interpolation=cv2.INTER_LINEAR)
            ox = (nw - w) // 2
            oy = (nh - h) // 2
            crop = scaled[oy : oy + h, ox : ox + w]
            if crop.shape[0] == h and crop.shape[1] == w:
                crop_rgb = np.ascontiguousarray(crop)
                cam = pygame.surfarray.make_surface(np.transpose(crop_rgb, (1, 0, 2)))
                panel.blit(cam, (0, 0))
            else:
                panel.fill((10, 40, 55, 220))
        else:
            panel.fill((10, 40, 55, 220))

        # Thick bright bones in window-local coordinates.
        for hand in hands:
            for a, b in HAND_BONES:
                pa = hand.points[a]
                pb = hand.points[b]
                la = (pa[0] - x, pa[1] - y)
                lb = (pb[0] - x, pb[1] - y)
                pygame.draw.line(panel, BONE, la, lb, 5)
            for p in hand.points:
                pygame.draw.circle(panel, WHITE, (int(p[0] - x), int(p[1] - y)), 4)

        self.screen.blit(panel, (x, y))
        # Border communicates state.
        return

    # -- drawing -----------------------------------------------------------
    def draw_pinch_rings(self, hands: list[Hand]) -> None:
        """Subtle thumb–index rings only — no wireframe hands in the normal view."""
        for hand in hands:
            thumb = hand.points[THUMB_TIP]
            index = hand.points[INDEX_TIP]
            center = midpoint(thumb, index)
            fill = max(0.0, min(1.0, hand.pinch_fill))
            radius = 10
            # Dim outline always; fill grows and shifts cyan→amber on pinch.
            pygame.draw.circle(self.screen, (200, 210, 220), (int(center[0]), int(center[1])), radius, 1)
            if fill > 0.02:
                r = int(radius * (0.25 + 0.75 * fill))
                color = (
                    int(CYAN[0] + (AMBER[0] - CYAN[0]) * fill),
                    int(CYAN[1] + (AMBER[1] - CYAN[1]) * fill),
                    int(CYAN[2] + (AMBER[2] - CYAN[2]) * fill),
                )
                pygame.draw.circle(self.screen, color, (int(center[0]), int(center[1])), r, 0 if fill > 0.85 else 2)

    def draw_trash(self, hot: bool) -> None:
        x, y, w, h = trash_zone_rect(self.screen_w, self.screen_h)
        color = TRASH if hot else (120, 130, 145)
        rect = pygame.Rect(int(x), int(y), int(w), int(h))
        overlay = pygame.Surface(rect.size, pygame.SRCALPHA)
        overlay.fill((*color, 55 if hot else 28))
        self.screen.blit(overlay, rect.topleft)
        pygame.draw.rect(self.screen, color, rect, 2, border_radius=10)
        label = self.small.render("trash", True, color)
        self.screen.blit(label, label.get_rect(center=rect.center))

    def draw_harp(self) -> None:
        # Live draft.
        if self.harp.draft is not None:
            d = self.harp.draft
            pygame.draw.line(self.screen, AMBER, d.a, d.b, 3)
            if self.harp.live_note:
                mid = midpoint(d.a, d.b)
                label = self.font.render(f"{self.harp.live_note}  {int(max(0, ((d.a[0]-d.b[0])**2+(d.a[1]-d.b[1])**2)**0.5))}px", True, AMBER)
                self.screen.blit(label, (mid[0] + 12, mid[1] - 10))

        for s in self.harp.strings:
            flash = s.flash
            base = CYAN if not s.near else (180, 240, 255)
            color = tuple(int(c + (255 - c) * flash) for c in base)
            width = 2 + int(6 * flash) + (1 if s.near else 0)
            # Visual vibration with decay.
            import math as _m
            wobble = _m.sin(time.time() * 42.0) * 7.0 * flash
            ax, ay = s.a
            bx, by = s.b
            # Perpendicular nudge.
            dx, dy = bx - ax, by - ay
            length = max(1.0, (dx * dx + dy * dy) ** 0.5)
            nx, ny = -dy / length, dx / length
            mid = midpoint(s.a, s.b)
            mid_w = (mid[0] + nx * wobble, mid[1] + ny * wobble)
            pygame.draw.line(self.screen, color, s.a, mid_w, width)
            pygame.draw.line(self.screen, color, mid_w, s.b, width)
            pygame.draw.circle(self.screen, color, (int(s.a[0]), int(s.a[1])), 5)
            pygame.draw.circle(self.screen, color, (int(s.b[0]), int(s.b[1])), 5)
            name = self.small.render(s.note_name, True, DIM)
            self.screen.blit(name, (mid[0] - name.get_width() // 2, mid[1] + 10))

        if self.harp.hint_visible and not self.harp.strings and self.harp.draft is None:
            hint = self.font.render("pinch and stretch to make a string", True, WHITE)
            self._blit_pill(
                hint,
                center=(self.screen_w // 2, self.screen_h // 2),
            )

    def _blit_pill(
        self,
        text: pygame.Surface,
        *,
        center: tuple[int, int] | None = None,
        topleft: tuple[int, int] | None = None,
        alpha: int = 180,
        pad_x: int = 18,
        pad_y: int = 10,
    ) -> pygame.Rect:
        """Semi-transparent dark pill behind UI text so it stays readable on camera."""
        w = text.get_width() + pad_x * 2
        h = text.get_height() + pad_y * 2
        bg = pygame.Surface((w, h), pygame.SRCALPHA)
        pygame.draw.rect(bg, (0, 0, 0, alpha), bg.get_rect(), border_radius=h // 2)
        if center is not None:
            rect = bg.get_rect(center=center)
        else:
            rect = bg.get_rect(topleft=topleft or (0, 0))
        self.screen.blit(bg, rect.topleft)
        self.screen.blit(text, text.get_rect(center=rect.center))
        return rect

    def draw_xray(self, frame_bgr, hands: list[Hand]) -> None:
        if self.xray.draft is not None:
            d = self.xray.draft
            from geometry import normalize_rect
            rect = normalize_rect(d.a[0], d.a[1], d.b[0], d.b[1], min_size=8)
            r = pygame.Rect(*[int(v) for v in rect])
            pygame.draw.rect(self.screen, AMBER, r, 2)

        for w in self.xray.windows:
            state_color = {
                "idle": CYAN,
                "hover": (160, 240, 255),
                "grab": AMBER,
                "drag": AMBER,
                "resize": MAGENTA,
            }.get(w.state, CYAN)
            self._xray_content(frame_bgr, w.rect, hands)
            r = pygame.Rect(*[int(v) for v in w.rect])
            width = 3 if w.state in ("drag", "resize", "grab") else 2
            pygame.draw.rect(self.screen, state_color, r, width)
            tag = self.small.render(f"XRAY · {w.state}", True, state_color)
            self.screen.blit(tag, (r.x + 10, r.y + 8))

    def draw_footer(self) -> None:
        mode = "HARP" if self.mode == "harp" else "X-RAY"
        scale = self.harp.scale_name
        extra = ""
        if self.mode == "harp" and self.harp.last_note:
            extra = f"  last:{self.harp.last_note}"
        if self.mode == "harp" and self.harp.live_note:
            extra = f"  →{self.harp.live_note}"
        line = f"{mode}  scale:{scale}{extra}   [1] harp  [2] x-ray  [m] mirror  [s] scale  [esc] quit"
        surf = self.small.render(line, True, (220, 225, 235))
        # Measure pill height the same way _blit_pill does, then pin to the bottom.
        pill_h = surf.get_height() + 10 * 2
        self._blit_pill(
            surf,
            topleft=(16, self.screen_h - pill_h - 12),
            alpha=180,
            pad_x=16,
            pad_y=10,
        )

    # -- loop --------------------------------------------------------------
    def handle_events(self) -> None:
        for event in pygame.event.get():
            if event.type == pygame.QUIT:
                self._running = False
            elif event.type == pygame.KEYDOWN:
                if event.key in (pygame.K_q, pygame.K_ESCAPE):
                    self._running = False
                elif event.key == pygame.K_1:
                    self.mode = "harp"
                elif event.key == pygame.K_2:
                    self.mode = "xray"
                elif event.key == pygame.K_m:
                    self.mirror = not self.mirror
                    setter = getattr(self.source, "set_mirror", None)
                    if setter:
                        setter(self.mirror)
                elif event.key == pygame.K_s and self.mode == "harp":
                    self.harp.cycle_scale()

    def tick(self) -> None:
        self.handle_events()
        snap = self.source.poll()
        hands = snap.hands
        self._blit_camera(snap.frame_bgr)

        trash_hot = False
        if self.mode == "harp":
            self.harp.update(hands)
            self.draw_harp()
            trash_hot = self.harp.trash_hot
        else:
            self.xray.update(hands)
            self.draw_xray(snap.frame_bgr, hands)
            trash_hot = self.xray.trash_hot

        self.draw_trash(trash_hot)
        self.draw_pinch_rings(hands)
        self.draw_footer()
        pygame.display.flip()
        self.clock.tick(60)

    def run(self, max_frames: int | None = None) -> None:
        frames = 0
        try:
            while self._running:
                self.tick()
                frames += 1
                if max_frames is not None and frames >= max_frames:
                    break
        finally:
            close = getattr(self.source, "close", None)
            if close:
                close()
            pygame.quit()


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument(
        "--source",
        choices=["webcam", "husky", "mouse", "synthetic"],
        default="webcam",
        help="hand input source (default: webcam)",
    )
    parser.add_argument("--port", help="serial port for --source husky")
    parser.add_argument("--baud", type=int, default=115200)
    parser.add_argument("--camera", type=int, default=0, help="OpenCV camera index")
    parser.add_argument("--windowed", action="store_true", help="run in a window instead of fullscreen")
    parser.add_argument("--no-mirror", action="store_true", help="disable selfie mirroring")
    parser.add_argument("--debug", action="store_true")
    parser.add_argument(
        "--smoke-frames",
        type=int,
        default=0,
        help="if >0, run this many frames then exit (for headless smoke)",
    )
    return parser


def main(argv: list[str] | None = None) -> None:
    parser = build_arg_parser()
    args = parser.parse_args(argv)

    # Probe size before opening the real display for source construction.
    pygame.init()
    if args.windowed:
        size = (1280, 800)
    else:
        info = pygame.display.Info()
        size = (info.current_w or 1280, info.current_h or 800)
    pygame.quit()

    mirror = not args.no_mirror
    script = None
    if args.source == "synthetic":
        # A short gesture script: open hand drifts, then a pinch stretch.
        sw, sh = size
        script = []
        for i in range(30):
            script.append({
                "hands": [{
                    "points": SyntheticSource.open_hand(sw * 0.3 + i * 4, sh * 0.5, pinching=False),
                    "pinch": False,
                    "handedness": "Right",
                }]
            })
        for i in range(40):
            a = SyntheticSource.open_hand(sw * 0.35, sh * 0.45, pinching=True)
            b = SyntheticSource.open_hand(sw * 0.35 + 40 + i * 6, sh * 0.55, pinching=True)
            # Use right hand only stretching — one-hand create path via single hand in script.
            pts = SyntheticSource.open_hand(sw * 0.35 + i * 3, sh * 0.5, pinching=True)
            # Move index/thumb apart along x to stretch visually.
            pts[THUMB_TIP] = (sw * 0.35, sh * 0.5)
            pts[INDEX_TIP] = (sw * 0.35 + 90 + i * 5, sh * 0.5)
            script.append({"hands": [{"points": pts, "pinch": True, "handedness": "Right"}]})
        for i in range(20):
            script.append({"hands": [{"points": SyntheticSource.open_hand(sw * 0.55, sh * 0.5, pinching=False), "pinch": False}]})

    source = make_source(
        args.source,
        size,
        port=args.port,
        baud=args.baud,
        camera=args.camera,
        mirror=mirror,
        debug=args.debug,
        script=script,
    )
    app = App(source, fullscreen=not args.windowed, mirror=mirror)
    max_frames = args.smoke_frames if args.smoke_frames > 0 else None
    app.run(max_frames=max_frames)


if __name__ == "__main__":
    main()
