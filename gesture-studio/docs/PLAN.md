# Spatial Interface — Implementation Plan

Signed Bob the Buidler. Native macOS 15+ / Apple Silicon. Leave `huskylens-hud-harp/` alone.

## Pivot (current)

Dylan rejected Apple Vision as laggy with jittery pinches. **Default input is HuskyLens 2**:
MQTT hand keypoints (`usr/result/8`) + ffmpeg RTSP video. No on-Mac hand detector on that path.
FaceTime + Vision remains a fallback menu item (built-in camera preferred, not Continuity).

## Postmortem fixes (after 42161be on Dylan's M2)

Black window + kernel watchdog (~564 load) came from:
1. Mirror transform with NSView layer anchor `(0,0)` pushing frames off-screen
2. ffmpeg `-hwaccel videotoolbox` failing and burning CPU
3. Per-frame `CVPixelBufferCreate` + `CGImage` conversion
4. Crash-relaunches orphaning ffmpeg children (no stdin EOF / no stale kill / no singleton)

**Now:** software `-threads 2` → pooled BGRA → `AVSampleBufferDisplayLayer` with anchor `(0.5,0.5)` mirror; one ffmpeg child with all-pipes-close → SIGTERM → SIGKILL; precise child record (pid/path/start); singleton flock + `applicationWillTerminate`; depth-1 frame slot + MQTT inbox depth 2; reconnect 1/2/4… stop after 5; perf sampled every 2s off-main via libproc (no `/bin/ps` on the display link).

## Goals / non-goals

**Do:** resizable window (~1280×800), HuskyLens MQTT + RTSP at full brightness, One Euro + ≤50 ms tip extrapolation, 3-frame pinch engage + min-length discard, strings + X-ray windows, Karplus–Strong audio, JSONL replay, dev file video, instrumentation, CI tests.

**Don't:** auto-fullscreen, dimmed video, skeletons outside X-ray, Mac Vision on HuskyLens frames, `-hwaccel videotoolbox`, per-frame CGImage, unbounded Task/actor hops, tight reconnect loops.

## Modules

| Module | Responsibility |
|---|---|
| `HuskyLensMQTTParser` | named + `extended` (84-byte LE int16) keypoints; drop exact duplicate payloads |
| `MQTTClient311` | MQTT 3.1.1 subscribe + capped reconnect |
| `FFmpegRTSPVideoSource` / `FFmpegLifecycle` | one ffmpeg child, software decode, pool, stale kill |
| `MirrorGeometry` | anchor-centered mirror layout (unit tested) |
| `HuskyLensHandSource` | MQTT inbox depth 2 → serial consumer → HandTracker |
| `JSONLReplaySource` | recorded MQTT JSONL for hardware-free gesture tests |
| `GestureClassifier` / `PinchTracker` | hand-size pinch ratio, hysteresis, 3-frame engage, four-finger x-ray |
| `StringWorld` / `WindowWorld` | strings + windows (prior behavior preserved) |
| `PluckEngine` | nonisolated static `@Sendable` source-node factory (CoreAudio IO thread safe) |
| Vision fallback | `AVCaptureFrameSource` + `HandPosePipeline` only when menu selects FaceTime |

Credits: `NOTICE` (air-harp, air-strings, Gesture-Lab, DFRobot HuskyLens MQTT).

## Perf log

`~/Library/Logs/GestureStudio/perf.log`: `kp_msgs_s`, `video_fps`, `app_cpu`, `threads`, `ffmpeg_children`, frame timing p50/p95, overlay fps.
