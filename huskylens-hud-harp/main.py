#!/usr/bin/env python3
"""
HuskyLens HUD Harp — step-one discovery build.

HuskyLens 2 tracks the hand (21 keypoints over UART); the laptop renders
two modes borrowed from two references:
  * HARP  — vertical glowing strings, pinch-cross to pluck (air-strings reel)
  * HUD   — pinch-drag window with an Xray hand-skeleton inside (Eli Utley reel)

Input sources:
  --source husky   real HuskyLens 2 via USB-to-TTL adapter (default with --port)
  --source arduino real HuskyLens 2 via the Arduino UNO bridge
  --source mouse   mouse cursor + hold button = pinch (default without --port)

Examples:
  python3 main.py --source mouse
  python3 main.py --source husky --port /dev/cu.usbserial-XXXX
  python3 main.py --source husky --port /dev/cu.usbserial-XXXX --debug

Keys: 1 = Harp, 2 = HUD, M = mirror toggle, Q/Esc = quit.
"""

import argparse
import math
import sys
import time

import numpy as np
import pygame

# --------------------------------------------------------------------------
# Config — tune these during discovery; they are the interface questions.
# --------------------------------------------------------------------------
CAM_W, CAM_H = 640, 480          # HuskyLens 2 coordinate space
WIN_W, WIN_H = 1280, 800
MIRROR = True                    # selfie view: hand moves right, cursor right
SMOOTHING = 0.45                 # EMA factor for keypoints (0=frozen, 1=raw)
PINCH_ON = 0.32                  # thumb-index dist / hand scale to start pinch
PINCH_OFF = 0.45                 # ...and to release (hysteresis)
STRING_COUNT = 8
# C major pentatonic, C4 up — everything sounds good together.
SCALE = [261.63, 293.66, 329.63, 392.00, 440.00, 523.25, 587.33, 659.25]
NOTE_NAMES = ["C4", "D4", "E4", "G4", "A4", "C5", "D5", "E5"]

# MediaPipe-style 21-keypoint hand topology (wrist, then 4 per finger).
HAND_BONES = [
    (0, 1), (1, 2), (2, 3), (3, 4),          # thumb
    (0, 5), (5, 6), (6, 7), (7, 8),          # index
    (5, 9), (9, 10), (10, 11), (11, 12),     # middle
    (9, 13), (13, 14), (14, 15), (15, 16),   # ring
    (13, 17), (17, 18), (18, 19), (19, 20),  # pinky
    (0, 17),
]
WRIST, THUMB_TIP, INDEX_TIP, MIDDLE_MCP = 0, 4, 8, 9

BG = (8, 10, 18)
CYAN = (80, 220, 255)
MAGENTA = (255, 90, 200)
AMBER = (255, 190, 80)
WHITE = (240, 245, 255)
DIM = (110, 125, 155)


# --------------------------------------------------------------------------
# Audio: Karplus-Strong plucked string
# --------------------------------------------------------------------------
def init_audio():
    """Open the sound device. Return False (run silent) if it can't be opened."""
    try:
        # allowedchanges=0: SDL converts to the device's format, so the stereo
        # 16-bit arrays built below always match the mixer.
        pygame.mixer.init(frequency=44100, size=-16, channels=2, buffer=512,
                          allowedchanges=0)
    except (pygame.error, TypeError) as exc:
        try:
            pygame.mixer.init(frequency=44100, size=-16, channels=2, buffer=512)
        except pygame.error:
            print("WARNING: no sound device (%s). Running without sound." % exc)
            return False
    freq, size, channels = pygame.mixer.get_init()
    if size != -16 or channels != 2:
        print("WARNING: sound device format %s not supported. Running without sound."
              % ((freq, size, channels),))
        pygame.mixer.quit()
        return False
    return True


class PluckSynth:
    def __init__(self, sample_rate=44100):
        self.sr = sample_rate
        self.cache = {}

    def _render(self, freq):
        key = round(freq, 1)
        if key in self.cache:
            return self.cache[key]
        n = int(self.sr / freq)
        dur = 2.2
        total = int(self.sr * dur)
        buf = np.random.uniform(-1, 1, n).astype(np.float32)
        out = np.zeros(total, dtype=np.float32)
        decay = 0.996
        # Compute one period at a time. The last sample of a period uses the
        # newly updated first sample, matching the original sequential loop.
        for start in range(0, total, n):
            end = min(start + n, total)
            out[start:end] = buf[:end - start]
            nxt = np.empty_like(buf)
            nxt[:-1] = buf[1:]
            buf[:-1] = decay * 0.5 * (buf[:-1] + nxt[:-1])
            buf[-1] = decay * 0.5 * (buf[-1] + buf[0])
        # gentle fade-out to avoid clicks
        fade = int(self.sr * 0.05)
        out[-fade:] *= np.linspace(1, 0, fade, dtype=np.float32)
        out *= 0.55
        stereo = np.column_stack([out, out])
        sound = pygame.sndarray.make_sound((stereo * 32767).astype(np.int16))
        self.cache[key] = sound
        return sound

    def precompute(self, frequencies):
        for freq in frequencies:
            self._render(freq)

    def pluck(self, freq, velocity=0.8):
        velocity = max(0.15, min(1.0, velocity))
        sound = self._render(freq)
        channel = pygame.mixer.find_channel(True)
        if channel is not None:
            channel.set_volume(velocity)
            channel.play(sound)


# --------------------------------------------------------------------------
# Hand input sources. Each returns (keypoints, pinch_held) or (None, False).
# keypoints: list of 21 (x, y) in window pixels.
# --------------------------------------------------------------------------
def cam_to_win(x, y):
    if MIRROR:
        x = CAM_W - x
    return (x / CAM_W * WIN_W, y / CAM_H * WIN_H)


class MouseSource:
    """Fake hand around the cursor so the UI is testable without hardware."""

    def poll(self):
        mx, my = pygame.mouse.get_pos()
        held = pygame.mouse.get_pressed()[0]
        pts = []
        # wrist below cursor, fingers fanned; thumb meets index when held
        spread = 6 if held else 46
        layout = [
            (0, 120), (-52, 84), (-72, 56), (-84, 30), (-spread, 6),
            (-30, 44), (-34, 14), (-34, -16), (0, 0),
            (-4, 40), (-4, 4), (-4, -30), (-4, -58),
            (22, 44), (24, 12), (24, -18), (24, -44),
            (46, 54), (50, 30), (52, 8), (52, -12),
        ]
        for dx, dy in layout:
            pts.append((mx + dx, my + dy))
        return pts, held


FINGER_JOINTS = ["wrist"] + [
    finger + "_" + joint
    for finger, joints in [
        ("thumb", ["cmc", "mcp", "ip", "tip"]),
        ("index_finger", ["mcp", "pip", "dip", "tip"]),
        ("middle_finger", ["mcp", "pip", "dip", "tip"]),
        ("ring_finger", ["mcp", "pip", "dip", "tip"]),
        ("pinky_finger", ["mcp", "pip", "dip", "tip"]),
    ]
    for joint in joints
]


class HuskySource:
    """HuskyLens 2 hand keypoints over UART, directly or through an Arduino."""

    def __init__(self, port, baud=115200, debug=False, driver="dfrobot", arduino=False):
        self.debug = debug
        self.driver = driver
        if driver == "pyhuskylens":
            try:
                from pyhuskylens import HuskyLens, ALGORITHM_HAND_RECOGNITION_V2
            except ImportError as exc:
                sys.exit("Could not import PyHuskyLens 2.3+: %s. Run: pip install -r requirements.txt" % exc)
            try:
                self.hl = HuskyLens(port, baud=baud, debug=debug)
            except Exception as exc:
                sys.exit("Could not open HuskyLens: %s" % exc)
            algorithm = ALGORITHM_HAND_RECOGNITION_V2
        else:
            from husky_protocol import HuskyUART
            self.hl = HuskyUART(port, baud=baud, debug=debug, arduino=arduino)
            algorithm = 8
        if arduino and driver == "pyhuskylens":
            # PyHuskyLens detects the camera in its constructor. Retry detection
            # after the UNO has finished its reset.
            time.sleep(2.0)
            self.hl._detect_version()
        knocked = self.hl.knock()
        if debug:
            print("driver:", driver, "knock:", knocked)
            if driver == "pyhuskylens":
                print("detected HuskyLens version:", self.hl.version)
        if not knocked:
            print("WARNING: HuskyLens knock failed — check wiring, protocol=UART, baud.")
        if driver == "pyhuskylens" and knocked and self.hl.version != 2:
            sys.exit("Hand keypoints require a HuskyLens 2; detected version 1.")
        switched = self.hl.set_alg(algorithm)
        if debug:
            print("hand recognition switch:", switched)
        if not switched:
            print("WARNING: hand recognition switch not confirmed. Select Hand Recognition on the camera.")
        self._last_print = 0.0

    def close(self):
        close = getattr(self.hl, "close", None)
        if close is not None:
            close()
        else:
            uart = getattr(self.hl, "uart", None)
            if uart is not None and hasattr(uart, "close"):
                uart.close()

    @staticmethod
    def _keypoints(hand):
        """Read coordinate pairs or PyHuskyLens 2.3 Hand named attributes."""
        kps = getattr(hand, "keypoints", None)
        pts = []
        if kps is not None and len(kps) > 0:
            if len(kps) < 21:
                return None
            for kp in kps[:21]:
                if hasattr(kp, "x") and hasattr(kp, "y"):
                    pts.append((float(kp.x), float(kp.y)))
                else:
                    pts.append((float(kp[0]), float(kp[1])))
        else:
            for name in FINGER_JOINTS:
                x = getattr(hand, f"{name}_x", None)
                y = getattr(hand, f"{name}_y", None)
                if x is None or y is None:
                    return None
                pts.append((float(x), float(y)))
        if not all(math.isfinite(x) and math.isfinite(y) for x, y in pts):
            return None
        return pts

    def poll(self):
        trace = self.debug and time.time() - self._last_print > 0.5
        if trace:
            self._last_print = time.time()
        try:
            if self.driver == "dfrobot":
                hands = self.hl.get_hands(trace=trace)
            else:
                hands = self.hl.get_hands()
        except Exception as exc:  # keep the UI alive on serial hiccups
            if trace:
                print("get_hands error:", exc)
            return None, False
        if not hands:
            if trace:
                print("no hands received")
            return None, False
        hand = hands[0]
        try:
            pts = self._keypoints(hand)
        except (TypeError, ValueError, IndexError) as exc:
            if trace:
                print("keypoint error:", exc)
            pts = None
        if trace:
            print("hand:", hand)
            print("attrs:", [a for a in dir(hand) if not a.startswith("_")])
            if pts is None:
                print("Could not extract 21 keypoints; see attrs above.")
            else:
                print("camera keypoints:", [(round(x), round(y)) for x, y in pts])
        if pts is None:
            return None, False
        return [cam_to_win(x, y) for x, y in pts], None  # pinch computed by app


# --------------------------------------------------------------------------
# App
# --------------------------------------------------------------------------
class App:
    def __init__(self, source):
        pygame.init()
        self.audio = init_audio()
        self.screen = pygame.display.set_mode((WIN_W, WIN_H))
        pygame.display.set_caption("HuskyLens HUD Harp — discovery build")
        self.clock = pygame.time.Clock()
        self.font = pygame.font.SysFont("menlo,monospace", 20)
        self.big = pygame.font.SysFont("menlo,monospace", 30, bold=True)
        self.source = source
        self.synth = PluckSynth() if self.audio else None
        if self.synth is not None:
            self.synth.precompute(SCALE)
        self.mode = "harp"
        self.keypoints = None          # smoothed
        self.prev_tip = None
        self.pinch = False
        self.pinch_started = False
        # harp state
        self.string_flash = [0.0] * STRING_COUNT
        # HUD window state
        self.win_rect = pygame.Rect(440, 240, 400, 320)
        self.dragging = False
        self.drag_offset = (0, 0)
        self.last_note = ""

    # -- input -------------------------------------------------------------
    def update_hand(self):
        raw, held = self.source.poll()
        self.pinch_started = False
        if raw is None:
            self.keypoints = None
            self.prev_tip = None
            self.pinch = False
            self.dragging = False
            return
        if self.keypoints is None:
            self.keypoints = list(raw)
        else:
            a = SMOOTHING
            self.keypoints = [
                (ox + a * (nx - ox), oy + a * (ny - oy))
                for (ox, oy), (nx, ny) in zip(self.keypoints, raw)
            ]
        if held is not None:  # mouse source decides pinch directly
            new_pinch = held
        else:
            thumb = self.keypoints[THUMB_TIP]
            index = self.keypoints[INDEX_TIP]
            wrist = self.keypoints[WRIST]
            mcp = self.keypoints[MIDDLE_MCP]
            scale = max(1.0, math.dist(wrist, mcp))
            ratio = math.dist(thumb, index) / scale
            new_pinch = ratio < (PINCH_OFF if self.pinch else PINCH_ON)
        if new_pinch and not self.pinch:
            self.pinch_started = True
        self.pinch = new_pinch

    # -- harp --------------------------------------------------------------
    def string_xs(self):
        margin = 160
        step = (WIN_W - 2 * margin) / (STRING_COUNT - 1)
        return [margin + i * step for i in range(STRING_COUNT)]

    @staticmethod
    def crosses_string(prev, tip, sx):
        x0, y0 = prev
        x1, y1 = tip
        # Trigger on arrival, not again while resting on or leaving the string.
        if not ((x0 < sx <= x1) or (x1 <= sx < x0)):
            return False
        y = y0 + (y1 - y0) * (sx - x0) / (x1 - x0)
        return 120 < y < WIN_H - 120

    def update_harp(self):
        if not self.keypoints:
            return
        tip = self.keypoints[INDEX_TIP]
        if self.prev_tip and self.pinch:
            speed = math.dist(tip, self.prev_tip)
            for i, sx in enumerate(self.string_xs()):
                if self.crosses_string(self.prev_tip, tip, sx):
                    if self.synth is not None:
                        self.synth.pluck(SCALE[i], 0.35 + speed / 45.0)
                    self.string_flash[i] = 1.0
                    self.last_note = NOTE_NAMES[i]
        self.prev_tip = tip

    def draw_harp(self):
        for i, sx in enumerate(self.string_xs()):
            flash = self.string_flash[i]
            self.string_flash[i] = max(0.0, flash - 0.03)
            color = tuple(
                int(c + (255 - c) * flash) for c in (CYAN if i % 2 == 0 else MAGENTA)
            )
            width = 2 + int(5 * flash)
            wobble = math.sin(time.time() * 40) * 6 * flash
            pygame.draw.line(self.screen, color, (sx + wobble, 110), (sx, WIN_H - 110), width)
            label = self.font.render(NOTE_NAMES[i], True, DIM)
            self.screen.blit(label, (sx - label.get_width() // 2, WIN_H - 92))

    # -- HUD window ----------------------------------------------------------
    def update_hud(self):
        if not self.keypoints:
            return
        tip = self.keypoints[INDEX_TIP]
        if self.pinch_started and self.win_rect.collidepoint(tip):
            self.dragging = True
            self.drag_offset = (self.win_rect.x - tip[0], self.win_rect.y - tip[1])
        if self.dragging:
            if self.pinch:
                self.win_rect.x = int(tip[0] + self.drag_offset[0])
                self.win_rect.y = int(tip[1] + self.drag_offset[1])
                self.win_rect.clamp_ip(self.screen.get_rect())
            else:
                self.dragging = False

    def draw_hud(self):
        r = self.win_rect
        panel = pygame.Surface(r.size, pygame.SRCALPHA)
        panel.fill((20, 40, 70, 165))
        self.screen.blit(panel, r.topleft)
        pygame.draw.rect(self.screen, CYAN, r, 2, border_radius=14)
        title = self.font.render("XRAY // HAND", True, CYAN)
        self.screen.blit(title, (r.x + 16, r.y + 12))
        if self.keypoints:
            # Xray: skeleton scaled into the window, glowing bones.
            xs = [p[0] for p in self.keypoints]
            ys = [p[1] for p in self.keypoints]
            min_x, max_x = min(xs), max(xs)
            min_y, max_y = min(ys), max(ys)
            span = max(max_x - min_x, max_y - min_y, 1.0)
            scale = (min(r.width, r.height) - 90) / span
            cx, cy = r.centerx, r.centery + 18
            hx, hy = (min_x + max_x) / 2, (min_y + max_y) / 2
            mapped = [
                (cx + (x - hx) * scale, cy + (y - hy) * scale)
                for x, y in self.keypoints
            ]
            for a, b in HAND_BONES:
                pygame.draw.line(self.screen, (120, 255, 190), mapped[a], mapped[b], 3)
            for p in mapped:
                pygame.draw.circle(self.screen, WHITE, (int(p[0]), int(p[1])), 4)

    # -- shared drawing ------------------------------------------------------
    def draw_hand(self):
        if not self.keypoints:
            msg = self.big.render("show me a hand", True, DIM)
            self.screen.blit(msg, msg.get_rect(center=(WIN_W // 2, WIN_H // 2)))
            return
        for a, b in HAND_BONES:
            pygame.draw.line(self.screen, (60, 90, 140),
                             self.keypoints[a], self.keypoints[b], 2)
        for p in self.keypoints:
            pygame.draw.circle(self.screen, DIM, (int(p[0]), int(p[1])), 3)
        tip = self.keypoints[INDEX_TIP]
        color = AMBER if self.pinch else CYAN
        pygame.draw.circle(self.screen, color, (int(tip[0]), int(tip[1])),
                           16 if self.pinch else 11, 3)

    def draw_chrome(self):
        title = self.big.render(
            "HARP" if self.mode == "harp" else "HUD // XRAY", True, WHITE)
        self.screen.blit(title, (28, 22))
        hint = "pinch + sweep across strings" if self.mode == "harp" \
            else "pinch the window to drag it"
        self.screen.blit(self.font.render(hint, True, DIM), (28, 62))
        status = f"pinch: {'ON' if self.pinch else 'off'}"
        if self.last_note:
            status += f"   last note: {self.last_note}"
        status += "   [1] harp  [2] hud  [m] mirror  [q] quit"
        self.screen.blit(self.font.render(status, True, DIM), (28, WIN_H - 38))

    # -- main loop -----------------------------------------------------------
    def run(self):
        global MIRROR
        running = True
        while running:
            for event in pygame.event.get():
                if event.type == pygame.QUIT:
                    running = False
                elif event.type == pygame.KEYDOWN:
                    if event.key in (pygame.K_q, pygame.K_ESCAPE):
                        running = False
                    elif event.key in (pygame.K_1, pygame.K_2):
                        new_mode = "harp" if event.key == pygame.K_1 else "hud"
                        if new_mode != self.mode:
                            self.mode = new_mode
                            self.dragging = False
                            self.prev_tip = None
                    elif event.key == pygame.K_m:
                        MIRROR = not MIRROR
                        if not isinstance(self.source, MouseSource):
                            if self.keypoints:
                                self.keypoints = [(WIN_W - x, y) for x, y in self.keypoints]
                            self.prev_tip = None
                            self.dragging = False
            self.update_hand()
            if self.mode == "harp":
                self.update_harp()
            else:
                self.update_hud()
                self.prev_tip = self.keypoints[INDEX_TIP] if self.keypoints else None
            self.screen.fill(BG)
            if self.mode == "harp":
                self.draw_harp()
            else:
                self.draw_hud()
            self.draw_hand()
            self.draw_chrome()
            pygame.display.flip()
            self.clock.tick(60)
        close = getattr(self.source, "close", None)
        if close is not None:
            close()
        pygame.quit()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", choices=["husky", "arduino", "mouse"], default=None,
                        help="default: husky if --port is given, otherwise mouse")
    parser.add_argument("--port", help="serial port, e.g. /dev/cu.usbserial-XXXX")
    parser.add_argument("--baud", type=int, default=115200)
    parser.add_argument("--driver", choices=["dfrobot", "pyhuskylens"], default="dfrobot",
                        help="dfrobot supports current and older protocols; pyhuskylens uses that library")
    parser.add_argument("--debug", action="store_true",
                        help="print raw hand objects (protocol discovery)")
    args = parser.parse_args()

    if args.source is None:
        args.source = "husky" if args.port else "mouse"
        if args.source == "mouse":
            print("No --port given, starting in mouse mode. For the camera, run:")
            print("  python main.py --source husky --port /dev/cu.usbserial-XXXX")
    if args.source == "mouse":
        source = MouseSource()
    else:
        if not args.port:
            sys.exit("Husky source needs --port. Find it with: ls /dev/cu.*")
        source = HuskySource(args.port, baud=args.baud, debug=args.debug,
                            driver=args.driver, arduino=args.source == "arduino")
    App(source).run()


if __name__ == "__main__":
    main()
