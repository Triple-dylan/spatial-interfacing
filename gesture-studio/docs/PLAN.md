# Gesture Studio — Implementation Plan

Signed Bob the Buidler. Native macOS 15+ / Apple Silicon. Leave `huskylens-hud-harp/` alone.

## Pivot (current)

Dylan rejected Apple Vision as laggy with jittery pinches. **Default input is HuskyLens 2**:
MQTT hand keypoints (`usr/result/8`) + ffmpeg RTSP video. No on-Mac hand detector on that path.
FaceTime + Vision remains a fallback menu item (built-in camera preferred, not Continuity).

## Goals / non-goals

**Do:** resizable window (~1280×800), HuskyLens MQTT + RTSP (ffmpeg → BGRA → CALayer) at full
brightness, One Euro smoothing + ≤50 ms tip extrapolation, 3-frame pinch engage + min-length
discard, strings + X-ray windows, Karplus–Strong audio, JSONL replay, instrumentation, CI tests.

**Don't:** auto-fullscreen, dimmed video, skeletons outside X-ray, Mac Vision on HuskyLens frames,
hard-coded DEVELOPMENT_TEAM that breaks unsigned CI.

## Modules

| Module | Responsibility |
|---|---|
| `HuskyLensMQTTParser` | named + `extended` (84-byte LE int16) keypoints; drop exact duplicate payloads |
| `MQTTClient311` | MQTT 3.1.1 subscribe + auto-reconnect (CocoaMQTT-class alternative, MIT) |
| `FFmpegRTSPVideoSource` | `ffmpeg -rtsp_transport tcp … rawvideo bgra` → CVPixelBuffer |
| `HuskyLensHandSource` | MQTT → mirrored view joints → HandTracker mailbox (no Vision) |
| `JSONLReplaySource` | recorded MQTT JSONL for hardware-free gesture tests |
| `GestureClassifier` / `PinchTracker` | hand-size pinch ratio, hysteresis, 3-frame engage, four-finger x-ray |
| `StringWorld` / `WindowWorld` | strings + windows (prior behavior preserved) |
| `PluckEngine` | nonisolated static `@Sendable` source-node factory (CoreAudio IO thread safe) |
| Vision fallback | `AVCaptureFrameSource` + `HandPosePipeline` only when menu selects FaceTime |

Credits: `NOTICE` (air-harp, air-strings, Gesture-Lab, DFRobot HuskyLens MQTT).

## Perf log

`~/Library/Logs/GestureStudio/perf.log`: `kp_msgs_s`, `video_fps`, frame timing p50/p95, overlay fps.
