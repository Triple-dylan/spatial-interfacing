# Gesture Studio

Native macOS 15+ / Apple Silicon hand-gesture harp + X-ray windows. Built by **Bob the Buidler**.

Replaces the Python/pygame + MediaPipe prototype with AVFoundation preview, Vision hand pose, and Karplus–Strong audio.

## Mac commands

```bash
cd gesture-studio
./run.sh          # xcodegen + Debug build (DEVELOPMENT_TEAM default 3B7QGRNY9C) + open app
./test.sh         # xcodegen + xcodebuild test
```

Override the team: `DEVELOPMENT_TEAM=XXXXXXXX ./run.sh`

## Keys

- **M** — mirror toggle (default on)
- **S** — cycle scale (pentatonic → major → chromatic)
- **D** — debug 21 joints
- **P** — perf HUD (also logs every 2s to `~/Library/Logs/GestureStudio/perf.log`)

Events: `~/Library/Logs/GestureStudio/events.log`

## Layout

See `docs/PLAN.md`. Pure logic is under `GestureStudio/Core` with XCTest coverage; capture/Vision/audio are separate.
