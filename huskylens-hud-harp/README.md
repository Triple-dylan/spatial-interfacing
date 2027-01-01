# Spatial Harp / X-ray (webcam gestures)

Stand in front of your MacBook. Use your **real hands in the air** — no mouse in the intended loop.

- **Harp** — pinch and stretch to *build* strings anywhere on screen. Length sets the note (longer = lower). Open fingertips pluck them.
- **X-ray** — pinch to *populate* a window, then move and reshape it by hand. Inside the window the camera becomes an x-ray and hand bones appear; outside, you only see yourself and a small pinch ring.

The projector, walls, and face recognition are out of scope for this build.

## Mac quick start (webcam)

Dylan’s Mac runs **python.org Python 3.13**. MediaPipe `0.10.31` ships a `py3-none-macosx_11_0_arm64` wheel, so **3.13 is supported** on Apple Silicon with the pinned versions below. (If a future MediaPipe release drops that wheel, use Python 3.12.)

```bash
cd huskylens-hud-harp
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
python3 main.py
```

Fullscreen is the default. For a normal window:

```bash
python3 main.py --windowed
```

### Camera permission

macOS grants Camera access **per app**. Launch from **Terminal** (or another host app that already has Camera permission). The first run prompts that host for access; allow it under:

**System Settings → Privacy & Security → Camera**

If you start the app from an IDE or launcher without Camera permission, the feed stays black even though `python3 main.py` itself is fine from Terminal.

On first webcam use the app downloads `hand_landmarker.task` into a local `.cache/` directory (gitignored), using `certifi` for TLS (python.org Python 3.13 on macOS otherwise hits `SSL: CERTIFICATE_VERIFY_FAILED`).

### Dev fallbacks

```bash
# mouse = fingertip, hold button = pinch
python3 main.py --source mouse --windowed

# HuskyLens 2 over USB-TTL (still supported)
python3 main.py --source husky --port /dev/cu.usbserial-XXXX
```

## Gestures

### Shared
- **Pinch** = thumb tip to index tip. A small ring at that point fills and turns amber within ~100 ms when a pinch registers.
- No skeleton overlay on the normal camera view — your real hands *are* the hands. Bones show **only inside** an X-ray window.

### Harp (`1`)
- **Create (one hand):** pinch in empty space, stretch, release.
- **Create (two hands):** pinch with both hands, stretch the string between them, release.
- While stretching, live length + note name are shown.
- **Edit:** pinch an endpoint to re-stretch; pinch the middle to move.
- **Delete:** drag to the trash corner (highlights) or fling off-screen.
- **Play:** with an *open* hand, cross a string with index or middle fingertip.
- **`S`** cycles scale: pentatonic → major → chromatic (default C major pentatonic).

### X-ray (`2`)
- **Populate:** two-hand pinch and pull apart, or one-hand pinch-drag a rectangle.
- **Move:** pinch inside and drag.
- **Shape:** pinch a corner/edge to resize to any aspect ratio; two-hand pinch inside drags opposite corners.
- **Delete:** drag to the trash corner.
- Window chrome shows state: idle / hover / grab / drag / resize.

## Keys

| Key | Action |
|-----|--------|
| `1` | Harp mode |
| `2` | X-ray mode |
| `M` | Mirror toggle |
| `S` | Cycle harp scale |
| `Esc` / `Q` | Quit |

## Tests / headless smoke

```bash
pip install -r requirements-dev.txt
SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy pytest -q
SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy python3 main.py --source synthetic --windowed --smoke-frames 90
```

## Notes

- Default source is `--source webcam` (OpenCV + MediaPipe Tasks `HandLandmarker`, VIDEO mode).
- Capture/inference run on a background thread; the pygame loop reads the latest hands.
- Karplus–Strong plucks are cached per note; mixer buffer is small for low latency.
- HuskyLens UART wiring notes from earlier discovery builds still apply if you use `--source husky`.
