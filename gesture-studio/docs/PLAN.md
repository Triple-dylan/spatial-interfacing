# Gesture Studio — Implementation Plan

Signed Bob the Buidler. Native macOS 15+ / Apple Silicon replacement for the
Python MediaPipe prototype (`bob/webcam-gestures`). Leave `huskylens-hud-harp/` alone.

## Goals / non-goals

**Do:** resizable window (~1280×800), AVFoundation preview at full brightness,
Vision hands (≤2), overlay aligned via `layerPointConverted(fromCaptureDevicePoint:)`,
strings + X-ray windows, Karplus–Strong audio, instrumentation, CI unit tests.

**Don't:** auto-fullscreen, CPU frame scaling for display, dimmed video, skeletons
outside X-ray, hard-coded DEVELOPMENT_TEAM that breaks unsigned CI, HuskyLens RTSP
(stub only).

## Phase 1 — Pure logic (TDD / XCTest first)

| Module | Responsibility | Tests |
|---|---|---|
| `Geometry` | dist, segments, trash zone, corner/edge hit, spring | intersection, hit-tests, trash |
| `PitchMapping` | length÷diagonal → quantized scale (~3 octaves); S cycles | longer→lower, scale cycle |
| `OneEuroFilter` / `PointSmoother` | smooth UI joints; never delay pinch | first sample passthrough, smoothing |
| `GestureClassifier` | index+thumb pinch (hysteresis) vs four-finger pinch; middle/ring clear of thumb | hysteresis, no confusion |
| `HandTracker` | stable IDs: nearest wrist/centroid + chirality tiebreak; ~150 ms dropout hold | order swap, dropout, chirality |
| `FrameSequencer` | consume each tracking result once by sequence number; render never re-reads same snapshot | repeated frame → exactly one pluck |
| `EventBus` / gesture emitters | exactly-once: pinch start/end, string create/commit, pluck, window create/lock, grab/release | no double-fire; two-hand isolation |
| `PluckDebounce` | per (fingertip, string) cooldown | same tip/string silenced; other tip OK |
| `StringWorld` | create / edit / move / trash / pluck via segment cross | create, grab, delete, pluck — assert resulting positions |
| `WindowWorld` | four-finger create+spread lock (~300 ms); two-hand stretch allows second pinch join ≤250 ms; move/resize/trash; windows hit before strings; surviving hand keeps pinch/grab when peer drops | create/lock, join window, peer dropout, resize asserts size/pos |
| `PreviewMapping` | Vision norm (BL) → capture-device norm (TL) → view via same aspect-fill crop as preview; X-ray crop uses identical transform | 1920×1080→1280×800 + 4:3→16:10 known-point map; crop not whole-frame squash |
| `KarplusStrong` | fractional delay, 2–5 ms attack, voice pool with oldest-steal (new pluck never cuts a still-ringing note unless all voices busy) | ±5 cents; polyphony/steal; no vacuous asserts |

## Phase 2 — Camera / Vision / audio plumbing

- `FrameSource` protocol; `AVCaptureFrameSource` (best ≥30 fps format, prefer 1080p60);
  `HuskyLensRTSPFrameSource` stub + extension point (`rtsp://<ip>:8554/live`).
- Device picker (all video devices, Continuity Camera preferred, remember choice).
- `AVCaptureVideoPreviewLayer` full brightness, mirrored default (`M` toggles).
- Vision `VNDetectHumanHandPoseRequest` maxHands=2 on serial queue,
  `alwaysDiscardsLateVideoFrames=true`; confidence < 0.3 ignored; publish `@MainActor`.
- Overlay: Canvas/CALayer; `D` debug 21 joints; pinch ring + 4-dot cluster only outside X-ray.
- Audio: `AVAudioEngine` small IO buffer, cached/render-block KS, <20 ms detect→start.
- Denied/restricted/no-camera: clear message + button → System Settings → Privacy & Security → Camera.
- Perf (`P`): cam fps, Vision p50/p95 ms, overlay fps, pluck latency; log every 2 s to
  `~/Library/Logs/GestureStudio/perf.log`; events to `events.log`.

## Phase 3 — App shell

- XcodeGen `project.yml` → product **Gesture Studio**, `com.dylandahl.gesturestudio`,
  `NSCameraUsageDescription`, automatic signing, `DEVELOPMENT_TEAM` via build setting.
- `run.sh` / `test.sh`; GHA `macos-latest` with `CODE_SIGNING_ALLOWED=NO` (test + build).
- One screen, Reduce Motion honored, spring settle on release.

## Self-review checklist (Phase 4)

- [x] No state mutated off the main actor (UI / worlds / published models on MainActor; Vision publishes via mailbox).
- [x] Hot paths reuse Vision request/handler; KS voices preallocated; mailbox/sequencer avoid re-processing.
- [x] Capture + Vision off the main thread (session + vision queues).
- [x] Swift 6 strict concurrency aimed (`SWIFT_STRICT_CONCURRENCY: complete`).
- [x] Overlay / X-ray crop share `PreviewMapping` aspect-fill + mirror (same as preview gravity).
- [x] Hand tracks use persistent IDs + 150 ms hold; not Vision array index.
- [x] Frame sequence consume-once; gesture events exactly-once; pluck debounce per tip×string.
- [x] Two-hand join ≤250 ms; peer dropout keeps surviving grab.
- [x] KS fractional delay, ±5 cents test, attack ramp, oldest-steal polyphony.
- [x] Camera denial UX with System Settings button.
- [x] Never auto-fullscreen; default ~1280×800 resizable window.
