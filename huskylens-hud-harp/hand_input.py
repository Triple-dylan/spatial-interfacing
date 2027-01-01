"""Unified hand input sources: webcam (default), HuskyLens, mouse, synthetic."""

from __future__ import annotations

import math
import sys
import threading
import time
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path
from typing import Optional, Protocol

import numpy as np

from filters import PinchTracker, PointSmoother
from geometry import Point

WRIST, THUMB_TIP, INDEX_TIP, MIDDLE_MCP, MIDDLE_TIP = 0, 4, 8, 9, 12

MODEL_URL = (
    "https://storage.googleapis.com/mediapipe-models/"
    "hand_landmarker/hand_landmarker/float16/latest/hand_landmarker.task"
)
CACHE_DIR = Path(__file__).resolve().parent / ".cache"
MODEL_PATH = CACHE_DIR / "hand_landmarker.task"


@dataclass
class Hand:
    """One tracked hand in screen pixels."""

    points: list[Point]          # 21 smoothed screen points
    raw_points: list[Point]      # unsmoothed — used for pinch commit + pluck
    handedness: str              # "Left" | "Right" | "Unknown"
    pinching: bool = False
    pinch_started: bool = False
    pinch_released: bool = False
    pinch_fill: float = 0.0      # 0..1 ring fill
    prev_index: Optional[Point] = None
    prev_middle: Optional[Point] = None


@dataclass
class FrameSnapshot:
    hands: list[Hand] = field(default_factory=list)
    frame_bgr: Optional[np.ndarray] = None  # camera pixels, already mirrored if source mirrors
    timestamp_ms: int = 0


class HandSource(Protocol):
    def poll(self) -> FrameSnapshot: ...

    def close(self) -> None: ...


def ensure_hand_landmarker_model(path: Path = MODEL_PATH) -> Path:
    """Download the MediaPipe hand landmarker model into a gitignored cache.

    python.org Python on macOS often lacks system CA certs, so plain
    urllib.urlretrieve raises SSL: CERTIFICATE_VERIFY_FAILED. We build an
    SSL context from certifi's CA bundle instead.
    """
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists() and path.stat().st_size > 0:
        return path

    import ssl

    import certifi

    tmp = path.with_suffix(".task.partial")
    try:
        ctx = ssl.create_default_context(cafile=certifi.where())
        with urllib.request.urlopen(MODEL_URL, context=ctx, timeout=120) as resp:
            tmp.write_bytes(resp.read())
        if not tmp.exists() or tmp.stat().st_size <= 0:
            raise RuntimeError("download produced an empty file")
        tmp.replace(path)
    except SystemExit:
        raise
    except Exception as exc:
        if tmp.exists():
            try:
                tmp.unlink()
            except OSError:
                pass
        raise SystemExit(
            "Failed to download the MediaPipe hand landmarker model.\n"
            f"  URL:  {MODEL_URL}\n"
            f"  Dest: {path}\n"
            f"  Error: {exc}\n"
            "Check your network connection. You can also download that URL\n"
            "manually in a browser and save it to the Dest path above."
        ) from exc
    return path


def map_norm_to_screen(
    nx: float,
    ny: float,
    screen_w: float,
    screen_h: float,
    *,
    mirror: bool,
) -> Point:
    """Map MediaPipe normalized image coords to screen pixels explicitly."""
    x = (1.0 - nx) if mirror else nx
    return (x * screen_w, ny * screen_h)


def map_cam_to_screen(
    x: float,
    y: float,
    cam_w: float,
    cam_h: float,
    screen_w: float,
    screen_h: float,
    *,
    mirror: bool,
) -> Point:
    if mirror:
        x = cam_w - x
    return (x / cam_w * screen_w, y / cam_h * screen_h)


class _HandTrackState:
    def __init__(self) -> None:
        self.smoother = PointSmoother()
        self.pinch = PinchTracker()
        self.prev_index: Optional[Point] = None
        self.prev_middle: Optional[Point] = None
        self.last_t = time.perf_counter()

    def build(self, raw_points: list[Point], handedness: str, force_pinch: bool | None = None) -> Hand:
        now = time.perf_counter()
        dt = max(1e-3, now - self.last_t)
        self.last_t = now
        smoothed = self.smoother.smooth(raw_points, now)
        if force_pinch is None:
            pinching, started, released, fill = self.pinch.update(raw_points, dt)
        else:
            started = force_pinch and not self.pinch.pinching
            released = (not force_pinch) and self.pinch.pinching
            self.pinch.pinching = force_pinch
            target = 1.0 if force_pinch else 0.0
            alpha = 1.0 - math.exp(-dt / 0.10)
            self.pinch.fill += (target - self.pinch.fill) * alpha
            if started:
                self.pinch.fill = max(self.pinch.fill, 0.85)
            pinching, fill = force_pinch, self.pinch.fill
        hand = Hand(
            points=smoothed,
            raw_points=list(raw_points),
            handedness=handedness,
            pinching=pinching,
            pinch_started=started,
            pinch_released=released,
            pinch_fill=fill,
            prev_index=self.prev_index,
            prev_middle=self.prev_middle,
        )
        # Advance previous tips from RAW positions so pluck is never lag-smoothed.
        self.prev_index = raw_points[INDEX_TIP]
        self.prev_middle = raw_points[MIDDLE_TIP]
        return hand


# --------------------------------------------------------------------------
# Mouse — developer fallback only
# --------------------------------------------------------------------------
class MouseSource:
    """Fake hand around the cursor. Hold mouse button = pinch."""

    def __init__(self, screen_size: tuple[int, int], mirror: bool = True):
        self.screen_w, self.screen_h = screen_size
        self.mirror = mirror
        self._state = _HandTrackState()
        self._pygame = None

    def _pg(self):
        if self._pygame is None:
            import pygame
            self._pygame = pygame
        return self._pygame

    def poll(self) -> FrameSnapshot:
        pygame = self._pg()
        mx, my = pygame.mouse.get_pos()
        held = bool(pygame.mouse.get_pressed()[0])
        spread = 6 if held else 46
        layout = [
            (0, 120), (-52, 84), (-72, 56), (-84, 30), (-spread, 6),
            (-30, 44), (-34, 14), (-34, -16), (0, 0),
            (-4, 40), (-4, 4), (-4, -30), (-4, -58),
            (22, 44), (24, 12), (24, -18), (24, -44),
            (46, 54), (50, 30), (52, 8), (52, -12),
        ]
        pts = [(mx + dx, my + dy) for dx, dy in layout]
        hand = self._state.build(pts, "Right", force_pinch=held)
        return FrameSnapshot(hands=[hand], frame_bgr=None)

    def close(self) -> None:
        pass


# --------------------------------------------------------------------------
# HuskyLens — still supported through the same interface
# --------------------------------------------------------------------------
class HuskySource:
    """HuskyLens 2 hand keypoints via PyHuskyLens over UART."""

    def __init__(
        self,
        port: str,
        screen_size: tuple[int, int],
        *,
        baud: int = 115200,
        cam_size: tuple[int, int] = (640, 480),
        mirror: bool = True,
        debug: bool = False,
    ):
        try:
            from pyhuskylens import HuskyLens, ALGORITHM_HAND_RECOGNITION
        except ImportError:
            try:
                from pyhuskylens import HuskyLens, ALGORITHM_HAND_RECOGNITION_V2 as ALGORITHM_HAND_RECOGNITION
            except ImportError as exc:
                sys.exit(f"PyHuskyLens not installed ({exc}). Run: pip install -r requirements.txt")
        self.screen_w, self.screen_h = screen_size
        self.cam_w, self.cam_h = cam_size
        self.mirror = mirror
        self.debug = debug
        self.hl = HuskyLens(port, baud=baud)
        if not self.hl.knock():
            print("WARNING: HuskyLens knock failed — check wiring, protocol=UART, baud.")
        self.hl.set_alg(ALGORITHM_HAND_RECOGNITION)
        self._state = _HandTrackState()
        self._last_print = 0.0

    def close(self) -> None:
        uart = getattr(self.hl, "uart", None)
        if uart is not None and hasattr(uart, "close"):
            uart.close()

    @staticmethod
    def _keypoints(hand) -> list[Point] | None:
        kps = getattr(hand, "keypoints", None)
        if kps and len(kps) >= 21:
            pts = []
            for kp in kps[:21]:
                if hasattr(kp, "x") and hasattr(kp, "y"):
                    pts.append((float(kp.x), float(kp.y)))
                else:
                    pts.append((float(kp[0]), float(kp[1])))
            return pts
        names = [
            "wrist", "thumb_cmc", "thumb_mcp", "thumb_ip", "thumb_tip",
            "index_mcp", "index_pip", "index_dip", "index_tip",
            "middle_mcp", "middle_pip", "middle_dip", "middle_tip",
            "ring_mcp", "ring_pip", "ring_dip", "ring_tip",
            "pinky_mcp", "pinky_pip", "pinky_dip", "pinky_tip",
        ]
        # PyHuskyLens 2.3 style
        alt = [
            "wrist",
            "thumb_cmc", "thumb_mcp", "thumb_ip", "thumb_tip",
            "index_finger_mcp", "index_finger_pip", "index_finger_dip", "index_finger_tip",
            "middle_finger_mcp", "middle_finger_pip", "middle_finger_dip", "middle_finger_tip",
            "ring_finger_mcp", "ring_finger_pip", "ring_finger_dip", "ring_finger_tip",
            "pinky_finger_mcp", "pinky_finger_pip", "pinky_finger_dip", "pinky_finger_tip",
        ]
        for name_set in (names, alt):
            pts = []
            ok = True
            for name in name_set:
                x = getattr(hand, f"{name}_x", None)
                y = getattr(hand, f"{name}_y", None)
                if x is None or y is None:
                    ok = False
                    break
                pts.append((float(x), float(y)))
            if ok:
                return pts
        return None

    def poll(self) -> FrameSnapshot:
        try:
            hands = self.hl.get_hands()
        except Exception as exc:
            if self.debug:
                print("get_hands error:", exc)
            return FrameSnapshot()
        if not hands:
            return FrameSnapshot()
        hand = hands[0]
        if self.debug and time.time() - self._last_print > 0.5:
            self._last_print = time.time()
            print("hand:", hand)
        cam_pts = self._keypoints(hand)
        if cam_pts is None:
            return FrameSnapshot()
        screen_pts = [
            map_cam_to_screen(
                x, y, self.cam_w, self.cam_h, self.screen_w, self.screen_h, mirror=self.mirror
            )
            for x, y in cam_pts
        ]
        return FrameSnapshot(hands=[self._state.build(screen_pts, "Unknown")])


# --------------------------------------------------------------------------
# Webcam + MediaPipe Tasks HandLandmarker (default)
# --------------------------------------------------------------------------
class WebcamSource:
    """OpenCV capture + MediaPipe Tasks HandLandmarker on a background thread."""

    def __init__(
        self,
        screen_size: tuple[int, int],
        *,
        camera_index: int = 0,
        mirror: bool = True,
        max_hands: int = 2,
        model_path: Path | None = None,
    ):
        self.screen_w, self.screen_h = screen_size
        self.camera_index = camera_index
        self.mirror = mirror
        self.max_hands = max_hands
        self.model_path = Path(model_path) if model_path else ensure_hand_landmarker_model()

        self._lock = threading.Lock()
        self._latest = FrameSnapshot()
        self._states: dict[str, _HandTrackState] = {}
        self._stop = threading.Event()
        self._thread = threading.Thread(target=self._run, name="webcam-hands", daemon=True)
        self._thread.start()

    def set_mirror(self, mirror: bool) -> None:
        self.mirror = mirror

    def poll(self) -> FrameSnapshot:
        with self._lock:
            snap = self._latest
            # Hand objects are replaced each update; shallow copy list is enough.
            return FrameSnapshot(
                hands=list(snap.hands),
                frame_bgr=None if snap.frame_bgr is None else snap.frame_bgr.copy(),
                timestamp_ms=snap.timestamp_ms,
            )

    def close(self) -> None:
        self._stop.set()
        self._thread.join(timeout=2.0)

    def _run(self) -> None:
        import cv2
        from mediapipe.tasks.python import BaseOptions
        from mediapipe.tasks.python.vision import (
            HandLandmarker,
            HandLandmarkerOptions,
            RunningMode,
        )
        from mediapipe import Image as MpImage
        from mediapipe import ImageFormat

        options = HandLandmarkerOptions(
            base_options=BaseOptions(model_asset_path=str(self.model_path)),
            running_mode=RunningMode.VIDEO,
            num_hands=self.max_hands,
            min_hand_detection_confidence=0.5,
            min_hand_presence_confidence=0.5,
            min_tracking_confidence=0.5,
        )
        landmarker = HandLandmarker.create_from_options(options)
        cap = cv2.VideoCapture(self.camera_index)
        if not cap.isOpened():
            print(f"WARNING: could not open camera index {self.camera_index}")
        timestamp_ms = 0
        try:
            while not self._stop.is_set():
                ok, frame = cap.read()
                if not ok or frame is None:
                    time.sleep(0.01)
                    continue
                # Mirror the image for selfie view before inference when requested,
                # so landmarks and the displayed feed share the same space.
                if self.mirror:
                    frame = cv2.flip(frame, 1)
                rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)
                mp_image = MpImage(image_format=ImageFormat.SRGB, data=rgb)
                timestamp_ms += max(1, int(1000 / 30))
                result = landmarker.detect_for_video(mp_image, timestamp_ms)
                hands = self._hands_from_result(result, already_mirrored=True)
                with self._lock:
                    self._latest = FrameSnapshot(
                        hands=hands,
                        frame_bgr=frame,
                        timestamp_ms=timestamp_ms,
                    )
        finally:
            cap.release()
            landmarker.close()

    def _hands_from_result(self, result, *, already_mirrored: bool) -> list[Hand]:
        hands: list[Hand] = []
        if not result.hand_landmarks:
            self._states.clear()
            return hands
        handedness_list = result.handedness or []
        seen: set[str] = set()
        for i, landmarks in enumerate(result.hand_landmarks):
            label = "Unknown"
            if i < len(handedness_list) and handedness_list[i]:
                cat = handedness_list[i][0]
                label = getattr(cat, "category_name", None) or getattr(cat, "display_name", "Unknown")
            # MediaPipe handedness is from the person's perspective; after a
            # selfie flip the on-screen left/right still matches the label.
            key = f"{label}-{i}"
            seen.add(key)
            state = self._states.get(key)
            if state is None:
                state = _HandTrackState()
                self._states[key] = state
            pts: list[Point] = []
            for lm in landmarks:
                # Frame is already mirrored when mirror=True, so do not mirror again.
                pts.append(
                    map_norm_to_screen(
                        lm.x,
                        lm.y,
                        self.screen_w,
                        self.screen_h,
                        mirror=False if already_mirrored else self.mirror,
                    )
                )
            hands.append(state.build(pts, label))
        for key in list(self._states):
            if key not in seen:
                del self._states[key]
        return hands


# --------------------------------------------------------------------------
# Synthetic / replay — headless tests and smoke runs (no camera, no display)
# --------------------------------------------------------------------------
class SyntheticSource:
    """Deterministic hand frames for tests and headless smoke."""

    def __init__(
        self,
        screen_size: tuple[int, int],
        script: list[dict] | None = None,
        *,
        loop: bool = False,
        frame_size: tuple[int, int] = (640, 480),
    ):
        self.screen_w, self.screen_h = screen_size
        self.script = script or [{"hands": []}]
        self.loop = loop
        self.frame_size = frame_size
        self._i = 0
        self._states: dict[str, _HandTrackState] = {}

    @staticmethod
    def open_hand(cx: float, cy: float, *, pinching: bool = False, scale: float = 1.0) -> list[Point]:
        spread = 6 * scale if pinching else 46 * scale
        layout = [
            (0, 120), (-52, 84), (-72, 56), (-84, 30), (-spread, 6),
            (-30, 44), (-34, 14), (-34, -16), (0, 0),
            (-4, 40), (-4, 4), (-4, -30), (-4, -58),
            (22, 44), (24, 12), (24, -18), (24, -44),
            (46, 54), (50, 30), (52, 8), (52, -12),
        ]
        return [(cx + dx * scale, cy + dy * scale) for dx, dy in layout]

    def poll(self) -> FrameSnapshot:
        if not self.script:
            return FrameSnapshot(frame_bgr=self._blank())
        if self._i >= len(self.script):
            if self.loop:
                self._i = 0
                self._states.clear()
            else:
                self._i = len(self.script) - 1
        step = self.script[self._i]
        self._i += 1
        hands_out: list[Hand] = []
        for hi, h in enumerate(step.get("hands", [])):
            pts = h.get("points")
            if pts is None:
                pts = self.open_hand(
                    h.get("x", self.screen_w * 0.5),
                    h.get("y", self.screen_h * 0.5),
                    pinching=bool(h.get("pinch", False)),
                    scale=float(h.get("scale", 1.0)),
                )
            label = h.get("handedness", "Right" if hi == 0 else "Left")
            key = f"{label}-{hi}"
            state = self._states.setdefault(key, _HandTrackState())
            force = h.get("pinch")
            hands_out.append(state.build(list(pts), label, force_pinch=force if force is not None else None))
        # Drop stale trackers
        keep = {f"{hand.handedness}-{i}" for i, hand in enumerate(hands_out)}
        # keys above may not match exactly; rebuild each poll is fine for short scripts
        return FrameSnapshot(hands=hands_out, frame_bgr=self._blank(), timestamp_ms=self._i * 33)

    def _blank(self) -> np.ndarray:
        h, w = self.frame_size[1], self.frame_size[0]
        # Mild gradient so smoke rendering isn't a flat black failure mode.
        yy, xx = np.mgrid[0:h, 0:w]
        frame = np.zeros((h, w, 3), dtype=np.uint8)
        frame[:, :, 0] = (40 + xx // 8).clip(0, 255)
        frame[:, :, 1] = (30 + yy // 6).clip(0, 255)
        frame[:, :, 2] = 50
        return frame

    def close(self) -> None:
        pass


def make_source(
    name: str,
    screen_size: tuple[int, int],
    *,
    port: str | None = None,
    baud: int = 115200,
    camera: int = 0,
    mirror: bool = True,
    debug: bool = False,
    script: list[dict] | None = None,
) -> HandSource:
    if name == "webcam":
        return WebcamSource(screen_size, camera_index=camera, mirror=mirror)
    if name == "mouse":
        return MouseSource(screen_size, mirror=mirror)
    if name == "husky":
        if not port:
            sys.exit("Husky source needs --port. Find it with: ls /dev/cu.* /dev/tty.*")
        return HuskySource(port, screen_size, baud=baud, mirror=mirror, debug=debug)
    if name == "synthetic":
        return SyntheticSource(screen_size, script=script)
    sys.exit(f"Unknown source: {name}")
