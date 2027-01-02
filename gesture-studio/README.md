# Spatial Interface

Native macOS 15+ / Apple Silicon hand-gesture harp + X-ray windows. Built by **Bob the Buidler**.

Tracking comes from the **DFRobot HuskyLens 2** on-device hand model (MQTT keypoints + RTSP video). FaceTime + Apple Vision is a fallback menu item only — the Mac app does not run its own hand detector on the HuskyLens path.

## Hardware defaults

| | |
|---|---|
| Mac | `192.168.88.2` (USB-C RNDIS) |
| Camera | `192.168.88.1` |
| Video | `rtsp://192.168.88.1:8554/live` h264 1280×720@30 TCP (on-device skeleton stays) |
| MQTT | `192.168.88.1:1883` user `huskylens` / `dfrobot`, topic `usr/result/8` |

Requires `/opt/homebrew/bin/ffmpeg` for RTSP demux/decode (**software** `-threads 2`, no `-hwaccel videotoolbox`). Frames go through a `CVPixelBufferPool` into `AVSampleBufferDisplayLayer`.

## Mac commands

```bash
cd gesture-studio
./run.sh          # xcodegen + Debug build (DEVELOPMENT_TEAM default 3B7QGRNY9C) + open app
./test.sh         # xcodegen + xcodebuild test
```

Override the team: `DEVELOPMENT_TEAM=XXXXXXXX ./run.sh`

Replay without hardware:
- MQTT gestures: `GESTURE_STUDIO_REPLAY=/path/to/capture.jsonl` then pick **JSONL Replay**
- Video path: `GESTURE_STUDIO_VIDEO=/path/to/clip.mp4` (or `.h264`) then pick **Dev File (mp4/h264)**

## Keys

- **M** — mirror toggle (default on; video + keypoints mirrored together)
- **S** — cycle scale (pentatonic → major → chromatic)
- **D** — debug 21 joints
- **P** — perf HUD (also logs every 2s to `~/Library/Logs/GestureStudio/perf.log`)

Events: `~/Library/Logs/GestureStudio/events.log`

`perf.log` fields: `kp_msgs_s`, `video_fps`, `app_cpu`, `threads`, `ffmpeg_children`, frame timing.

Third-party credits: see `NOTICE`.

## Layout

See `docs/PLAN.md`. Pure logic is under `GestureStudio/Core` with XCTest coverage; HuskyLens MQTT/RTSP and Vision fallback are under `Capture/`.
