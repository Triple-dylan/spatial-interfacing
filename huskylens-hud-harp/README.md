# HuskyLens HUD Harp — step-one discovery build

HuskyLens 2 tracks your hand; your Mac renders two modes from the two
references: **Harp** (pinch-cross glowing strings to pluck) and
**HUD** (pinch-drag a window with an Xray hand-skeleton inside).
Projector + 3D mapping come later; this build is for learning how the
interface wants to feel.

## The one hardware gotcha

The HuskyLens 2 USB-C port is **power and firmware only — no data**.
Data comes out of the Gravity 4-pin port as UART at **115200 baud**.
So you need a USB-to-TTL serial adapter (CP2102 / FTDI / CH340, ~$8)
between the HuskyLens and your Mac:

| HuskyLens 2 | Adapter |
|---|---|
| TX | RX |
| RX | TX |
| GND | GND |
| VCC | leave unplugged; power the HuskyLens from its USB-C |

Also, in HuskyLens 2 settings set the protocol to **UART**.
Firmware 1.4.2+ is recommended (System Settings → Device Information).

## Setup

```bash
cd huskylens-hud-harp
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
```

## Run

Test the UI right now, no hardware (mouse = fingertip, hold button = pinch):

```bash
python3 main.py --source mouse
```

With the HuskyLens wired up (find your port with `ls /dev/tty.*`):

```bash
python3 main.py --source husky --port /dev/tty.usbserial-XXXX
```

If the hand doesn't show, add `--debug` — it prints the raw hand
objects so we can see exactly what your firmware sends.

## Controls

- **1** Harp mode — pinch and sweep across strings to pluck
- **2** HUD mode — pinch the window to grab and drag it
- **M** mirror toggle (if left/right feels backwards)
- **Q** quit

## Discovery knobs (top of main.py)

These are the interface questions this build exists to answer:

- `PINCH_ON` / `PINCH_OFF` — how tight a pinch counts, and release feel
- `SMOOTHING` — jitter vs. latency tradeoff
- `CAM_W` / `CAM_H` — if the cursor doesn't reach the screen edges,
  your firmware's coordinate space differs; adjust here

Notes for later phases: the pinch verb, window behavior, and harp
feel discovered here port into MimirVision; the projector build
(desk-plane homography first) reuses the same interaction model.
