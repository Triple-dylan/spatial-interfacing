# HuskyLens HUD Harp

HuskyLens 2 tracks your hand and the Mac renders two modes:
**Harp** (pinch and cross glowing strings to pluck) and
**HUD** (pinch-drag a window containing an X-ray hand skeleton).

Tested on Linux with dummy video and audio and with simulated serial data.
**Not yet tested on a Mac or with a real HuskyLens 2.**

## Setup

```bash
cd huskylens-hud-harp
rm -rf .venv
python3 -m venv .venv && source .venv/bin/activate
python -m pip install -r requirements.txt
python main.py
```

With no `--port`, the app starts in mouse mode. The cursor is the fingertip.
Hold the left mouse button to pinch.

The app uses `pygame-ce`, a drop-in version of pygame. Plain `pygame` has no
ready-made install for Python 3.14 or newer on macOS, so `pip install pygame`
tries to build it from source and fails. Start from a fresh `.venv` as above;
having both `pygame` and `pygame-ce` in one environment breaks the install.

If the Mac has no working sound output, the app prints a warning and runs
without sound instead of quitting.

## Connect the camera

Gravity UART is the documented interface for reading recognition results over
serial. Power the HuskyLens 2 through its own USB-C port. On the camera, open
**System Settings > Protocol Type** and choose **UART 115200**. The factory
default is I2C.

The earlier statement that USB-C carries no data was too broad. DFRobot documents
USB-C for more than power, including model transfer and other device data, and
the camera has a USB storage area. This app does not use USB-C to read hand
keypoints because DFRobot documents the Gravity UART and I2C interface for that.

To use the Arduino UNO R3, follow [arduino/README.md](arduino/README.md).
A dedicated USB-to-TTL adapter is simpler. Use a 3.3 V TTL adapter, not RS232:

| HuskyLens 2 Gravity | USB-to-TTL adapter |
|---|---|
| Green TX | RX |
| Blue RX | TX |
| Black GND | GND |
| Red VCC | Leave unplugged; power the camera from USB-C |

Find the port and start the app. On macOS use `/dev/cu.*` (not `/dev/tty.*`,
which can hang on USB serial). CH340 clone boards often show up as
`/dev/cu.wchusbserial-*`:

```bash
ls /dev/cu.*
python main.py --source husky --port /dev/cu.usbserial-XXXX --debug
```

For the Arduino sketch, use `--source arduino`, which also waits two seconds
while the board restarts.

## Drivers and debug output

The default driver, `husky_protocol.py`, uses pyserial and follows
[DFRobot's protocol](https://github.com/DFRobot/DFRobot_HuskylensV2/blob/master/HuskyLens2_Protocol.md).
DFRobot changed the fixed result header from 10 to 14 bytes on 2026-10-29.
The default driver decodes both layouts and checks packet checksums.

`pyhuskylens` 2.3.0 supports HuskyLens 1 and 2 over UART and I2C, including
21 hand keypoints on HuskyLens 2, but it only decodes the older 10-byte layout.
On a simulated packet in the current layout it returned incorrect coordinates.
You can still try it with older firmware by adding `--driver pyhuskylens`.
That library uses `ALGORITHM_HAND_RECOGNITION_V2` (8) and `get_hands()`,
and each `Hand` stores separate attributes such as `wrist_x`, `thumb_tip_x`
and `index_finger_tip_y`. It has no `keypoints` list.

With `--debug` enabled, look for:

1. Initial `tx:` and `rx:` lines, then `driver: dfrobot knock: True` and
   `hand recognition switch: True`. The response to a handshake or switch
   has command byte `1a`: `55 aa 1a ...`.
2. While showing a hand, `tx: 55 aa 01 08 00 ...`, then an `rx: 55 aa 1b ...`
   packet followed by `rx: 55 aa 1c 08 ...`.
3. `camera keypoints:` followed by 21 `(x, y)` pairs. The first is the wrist,
   the fifth (index 4) is the thumb tip, and the ninth (index 8) is the index
   tip, normally within 0 to 640 and 0 to 480. Move one finger and check that
   the matching point moves.

If there are no `rx:` lines, check that the camera is set to UART 115200,
that TX and RX are wired correctly for your connection, and that ground is shared.
`no hands received` can also appear briefly while the camera switches modes;
select Hand Recognition on the camera if it persists. Checksum or timeout errors
point to corrupted or missing serial data. Save the terminal output when reporting
a problem.

If `knock()` still fails after wiring and UART 115200 are confirmed, check the
camera firmware version under **System Settings > Device Information** before
flashing anything. Flashing firmware wipes the HuskyLens 2 USB drive (models and
files).

## Controls

- **1** Harp mode: pinch and sweep across strings to pluck
- **2** HUD mode: pinch inside the window to grab and drag it
- **M** mirror toggle
- **Q** or **Esc** quit

## Tests

```bash
python -m pip install -r requirements-dev.txt
python -m pytest -q
```

## Tuning

These are near the top of `main.py`:

- `PINCH_ON` / `PINCH_OFF`: pinch and release thresholds
- `SMOOTHING`: jitter versus latency
- `CAM_W` / `CAM_H`: camera coordinate space, 640 by 480
