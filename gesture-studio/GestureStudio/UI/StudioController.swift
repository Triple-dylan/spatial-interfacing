import AppKit
import AVFoundation
import Combine
import CoreVideo
import Foundation
import QuartzCore
import SwiftUI

@MainActor
public final class StudioController: ObservableObject {
    @Published public var cameraName: String = "HuskyLens 2"
    @Published public var devices: [AVCaptureDevice] = []
    @Published public var selectedDeviceID: String = ""
    @Published public var inputMode: InputSourceMode = .huskyLens
    @Published public var mirrored = true
    @Published public var showDebugJoints = false
    @Published public var showPerf = false
    @Published public var cameraAccess: CameraAccess = .notDetermined
    @Published public var connectionStatus: String = "idle"
    @Published public var hintVisible = true
    @Published public var liveNote = ""
    @Published public var scaleName: ScaleName = .pentatonic
    @Published public var tracks: [HandTrack] = []
    @Published public var strings: [HarpString] = []
    @Published public var windows: [XRayWindowModel] = []
    @Published public var trashHot = false
    @Published public var draftString: StringDraft?
    @Published public var draftWindow: WindowDraft?
    @Published public var perfText = ""
    @Published public var fatalInputError: String?

    public let visionFrameSource = AVCaptureFrameSource()
    public let pipeline = HandPosePipeline()
    public let huskyHands = HuskyLensHandSource()
    public let videoSource = FFmpegRTSPVideoSource()
    public let pixelStore = SampleBufferStore()
    public let pluckEngine = PluckEngine()
    public var session = StudioSession()
    public var replaySource: JSONLReplaySource?
    public let singletonLock = FFmpegLifecycle.SingletonLock()

    public var previewLayer: AVCaptureVideoPreviewLayer? {
        inputMode == .faceTimeVision ? visionFrameSource.previewLayer : nil
    }

    public var showsPixelPreview: Bool {
        switch inputMode {
        case .huskyLens, .replay, .devFile: return true
        case .faceTimeVision: return false
        }
    }

    private var displayLink: CVDisplayLink?
    private var visionTimes: [Double] = []
    private var cameraFrameTimes: [TimeInterval] = []
    private var overlayFrameTimes: [TimeInterval] = []
    private var lastOverlayTime: TimeInterval = 0
    private var frameTimingMs: [Double] = []
    private var videoFrameCounter: Int = 0

    public init() {
        visionFrameSource.delegate = self
        videoSource.delegate = self
        videoSource.sampleDelegate = self
        pipeline.onVisionMs = { [weak self] ms in
            // Bounded hop from Vision queue — not per MQTT/ffmpeg frame.
            DispatchQueue.main.async {
                self?.visionTimes.append(ms)
                if let self, self.visionTimes.count > 120 {
                    self.visionTimes.removeFirst(self.visionTimes.count - 120)
                }
            }
        }
        refreshDevices()
        cameraAccess = CameraPermission.currentAccess()
    }

    public func bootstrap() async {
        if !RuntimeContext.isRunningTests {
            if !singletonLock.acquire() {
                fatalInputError = "Another Gesture Studio instance is already running."
                connectionStatus = fatalInputError ?? "singleton lock failed"
                StudioLogger.shared.logEvent("singleton_lock_failed")
                return
            }
            // Always clear leftovers from prior crash-relaunches before touching the camera.
            let killed = FFmpegLifecycle.killStaleHuskyFFmpeg()
            if !killed.isEmpty {
                StudioLogger.shared.logEvent("killed_stale_ffmpeg pids=\(killed)")
            }
        }

        do {
            try pluckEngine.start()
        } catch {
            StudioLogger.shared.logEvent("audio_start_failed \(error.localizedDescription)")
        }
        startDisplayLoop()
        await startCurrentInput()
    }

    public func shutdown() {
        stopCurrentInput()
        singletonLock.release()
    }

    public func setInputMode(_ mode: InputSourceMode) {
        guard mode != inputMode else { return }
        stopCurrentInput()
        inputMode = mode
        Task { await startCurrentInput() }
    }

    private func stopCurrentInput() {
        visionFrameSource.stop()
        videoSource.stop()
        huskyHands.stop()
        replaySource?.stop()
        pipeline.reset()
        pixelStore.clear()
        connectionStatus = "stopped"
    }

    private func startCurrentInput() async {
        fatalInputError = nil
        huskyHands.viewSize = session.viewSize
        huskyHands.mirrored = mirrored
        pipeline.mirrored = mirrored
        pipeline.viewSize = session.viewSize
        pixelStore.setMirrored(mirrored)

        switch inputMode {
        case .huskyLens:
            cameraAccess = .authorized
            cameraName = "HuskyLens 2"
            connectionStatus = "starting huskylens"
            videoSource.setInput(.rtsp(FFmpegRTSPVideoSource.defaultURL))
            huskyHands.start()
            do {
                try videoSource.start()
                videoSource.setMirrored(mirrored)
            } catch {
                fatalInputError = error.localizedDescription
                connectionStatus = "video: \(error.localizedDescription)"
                StudioLogger.shared.logEvent("husky_video_failed \(error.localizedDescription)")
            }
        case .devFile:
            cameraAccess = .authorized
            guard let url = devFileURL() else {
                fatalInputError = "Set GESTURE_STUDIO_VIDEO to a .mp4 / .h264 file"
                connectionStatus = fatalInputError ?? ""
                cameraName = "Dev File"
                return
            }
            cameraName = "Dev File \(url.lastPathComponent)"
            connectionStatus = "dev file"
            videoSource.setInput(.file(url))
            // Optional JSONL alongside the video for gesture testing.
            if let replay = optionalReplayURL() {
                let source = JSONLReplaySource(url: replay, handSource: huskyHands)
                replaySource = source
                try? source.start()
            }
            do {
                try videoSource.start()
                videoSource.setMirrored(mirrored)
            } catch {
                fatalInputError = error.localizedDescription
                connectionStatus = "video: \(error.localizedDescription)"
            }
        case .faceTimeVision:
            cameraAccess = CameraPermission.currentAccess()
            if cameraAccess == .notDetermined {
                let ok = await CameraPermission.requestAccess()
                cameraAccess = ok ? .authorized : .denied
            } else {
                cameraAccess = CameraPermission.currentAccess()
            }
            guard cameraAccess == .authorized else { return }
            refreshDevices()
            do {
                try visionFrameSource.start()
                visionFrameSource.setMirrored(mirrored)
                cameraName = visionFrameSource.deviceName
                selectedDeviceID = visionFrameSource.deviceID
                connectionStatus = "facetime vision"
            } catch {
                if CameraPermission.currentAccess() != .authorized {
                    cameraAccess = CameraPermission.currentAccess()
                }
                connectionStatus = "camera failed"
            }
        case .replay:
            cameraAccess = .authorized
            cameraName = "JSONL Replay"
            connectionStatus = "replay"
            let url = replayURL()
            let replay = JSONLReplaySource(url: url, handSource: huskyHands)
            replaySource = replay
            do {
                try replay.start()
            } catch {
                connectionStatus = "replay: \(error.localizedDescription)"
            }
        }
    }

    private func replayURL() -> URL {
        if let env = ProcessInfo.processInfo.environment["GESTURE_STUDIO_REPLAY"],
           !env.isEmpty {
            return URL(fileURLWithPath: env)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/GestureStudio/replay.jsonl")
    }

    private func optionalReplayURL() -> URL? {
        if let env = ProcessInfo.processInfo.environment["GESTURE_STUDIO_REPLAY"],
           !env.isEmpty,
           FileManager.default.fileExists(atPath: env) {
            return URL(fileURLWithPath: env)
        }
        return nil
    }

    private func devFileURL() -> URL? {
        if let env = ProcessInfo.processInfo.environment["GESTURE_STUDIO_VIDEO"],
           !env.isEmpty,
           FileManager.default.fileExists(atPath: env) {
            return URL(fileURLWithPath: env)
        }
        return nil
    }

    public func refreshDevices() {
        devices = AVCaptureFrameSource.availableDevices()
    }

    public func selectDevice(id: String) {
        guard inputMode == .faceTimeVision else { return }
        guard let device = devices.first(where: { $0.uniqueID == id }) else { return }
        do {
            try visionFrameSource.selectDevice(device)
            selectedDeviceID = id
            cameraName = device.localizedName
        } catch {
            StudioLogger.shared.logEvent("device_select_failed \(error.localizedDescription)")
        }
    }

    public func toggleMirror() {
        mirrored.toggle()
        visionFrameSource.setMirrored(mirrored)
        videoSource.setMirrored(mirrored)
        huskyHands.setMirrored(mirrored)
        pipeline.mirrored = mirrored
        pixelStore.setMirrored(mirrored)
    }

    public func cycleScale() {
        scaleName = session.strings.cycleScale()
        strings = session.strings.strings
    }

    public func openCameraSettings() {
        CameraPermission.openSystemSettingsCamera()
    }

    public func updateViewSize(_ size: CGSize) {
        let v = Vec2(Double(size.width), Double(size.height))
        session.resize(to: v)
        pipeline.viewSize = v
        huskyHands.viewSize = v
    }

    private func startDisplayLoop() {
        var link: CVDisplayLink?
        CVDisplayLinkCreateWithActiveCGDisplays(&link)
        guard let link else { return }
        displayLink = link
        let callback: CVDisplayLinkOutputCallback = { _, _, _, _, _, context -> CVReturn in
            let controller = Unmanaged<StudioController>.fromOpaque(context!).takeUnretainedValue()
            DispatchQueue.main.async {
                controller.tickOverlay()
            }
            return kCVReturnSuccess
        }
        CVDisplayLinkSetOutputCallback(link, callback, Unmanaged.passUnretained(self).toOpaque())
        CVDisplayLinkStart(link)
    }

    private func tickOverlay() {
        let now = CACurrentMediaTime()
        if lastOverlayTime > 0 {
            overlayFrameTimes.append(now)
            overlayFrameTimes = overlayFrameTimes.filter { now - $0 < 1.0 }
            frameTimingMs.append((now - lastOverlayTime) * 1000)
            if frameTimingMs.count > 120 {
                frameTimingMs.removeFirst(frameTimingMs.count - 120)
            }
        }
        lastOverlayTime = now

        // Pull newest video sample without per-frame Task spam.
        if showsPixelPreview, let sample = videoSource.takeLatestSample() {
            pixelStore.enqueue(sample)
            videoFrameCounter &+= 1
            cameraFrameTimes.append(now)
        }

        // Poll MQTT status (serial consumer owns the inbox).
        if inputMode == .huskyLens || inputMode == .devFile {
            let status = huskyHands.currentStatus()
            if status != connectionStatus,
               fatalInputError == nil,
               videoSource.lastError == nil {
                connectionStatus = status
            }
            if let err = videoSource.lastError, reconnectExhausted(statusText: connectionStatus) || status.contains("failed after") {
                fatalInputError = err
                connectionStatus = err
            }
            if status.contains("failed after") {
                fatalInputError = status
            }
        }

        let mailbox = activeMailbox()
        if let frame = mailbox.consumeForGestures() {
            let events = session.process(frame)
            applySessionState()
            for event in events {
                StudioLogger.shared.logGesture(event)
                if case let .pluck(_, freq, _, _) = event {
                    pluckEngine.pluck(frequency: freq, detectedAt: now)
                }
            }
        } else if let peek = mailbox.peek() {
            tracks = peek.tracks
        }

        updatePerf(now: now)
    }

    private func reconnectExhausted(statusText: String) -> Bool {
        statusText.contains("failed after")
    }

    private func activeMailbox() -> HandFrameMailbox {
        switch inputMode {
        case .huskyLens, .replay, .devFile:
            return huskyHands.mailbox
        case .faceTimeVision:
            return pipeline.mailbox
        }
    }

    private func applySessionState() {
        strings = session.strings.strings
        windows = session.windows.windows
        trashHot = session.strings.trashHot || session.windows.trashHot
        draftString = session.strings.draft
        draftWindow = session.windows.draft
        liveNote = session.strings.liveNote
        hintVisible = session.strings.hintVisible
        tracks = session.handTracker.tracks
        if let peek = activeMailbox().peek() {
            tracks = peek.tracks
        }
    }

    private func updatePerf(now: TimeInterval) {
        cameraFrameTimes = cameraFrameTimes.filter { now - $0 < 1.0 }
        let camFPS = Double(cameraFrameTimes.count)
        let kpMsgs: Double
        switch inputMode {
        case .huskyLens, .replay, .devFile:
            kpMsgs = huskyHands.keypointMessagesPerSecond(now: now)
        case .faceTimeVision:
            kpMsgs = 0
        }
        let overlayFPS = Double(overlayFrameTimes.count)
        let sorted = visionTimes.sorted()
        let p50 = percentile(sorted, 0.50)
        let p95 = percentile(sorted, 0.95)
        let timingSorted = frameTimingMs.sorted()
        let frameP50 = percentile(timingSorted, 0.50)
        let frameP95 = percentile(timingSorted, 0.95)
        let cpu = ProcessMetrics.appCPUPercent()
        let threads = ProcessMetrics.threadCount()
        let ffmpegKids = FFmpegLifecycle.countHuskyFFmpegChildren()
        if showPerf {
            let pluck = pluckEngine.lastPluckLatencyMs.map { String(format: "%.1fms", $0) } ?? "n/a"
            perfText = String(
                format: "kp %.0f/s  video %.0f  cpu %.0f%%  thr %d  ffmpeg %d  frame p50 %.1f  pluck %@",
                kpMsgs, camFPS, cpu, threads, ffmpegKids, frameP50, pluck
            )
        }
        StudioLogger.shared.maybeWritePerf(
            keypointMsgsPerSec: kpMsgs,
            cameraFPS: camFPS,
            frameTimingP50: frameP50,
            frameTimingP95: frameP95,
            visionP50: p50,
            visionP95: p95,
            overlayFPS: overlayFPS,
            pluckLatencyMs: pluckEngine.lastPluckLatencyMs,
            appCPUPercent: cpu,
            threadCount: threads,
            ffmpegChildCount: ffmpegKids
        )
    }

    private func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * p)))
        return sorted[idx]
    }
}

extension StudioController: FrameSourceDelegate {
    public nonisolated func frameSource(
        _ source: FrameSource,
        didOutput sampleBuffer: CMSampleBuffer,
        orientation: CGImagePropertyOrientation
    ) {
        // Vision only for FaceTime fallback — never run a Mac hand detector on HuskyLens video.
        if source is AVCaptureFrameSource {
            pipeline.process(sampleBuffer: sampleBuffer, orientation: orientation)
            let t = CACurrentMediaTime()
            DispatchQueue.main.async {
                self.cameraFrameTimes.append(t)
            }
        }
        // HuskyLens samples are taken via takeLatestSample() on the display link.
    }

    public nonisolated func frameSource(_ source: FrameSource, didFail error: Error) {
        let message = error.localizedDescription
        DispatchQueue.main.async {
            StudioLogger.shared.logEvent("frame_source_error \(message)")
            self.connectionStatus = message
            // Only hard-stop the UI after the capped reconnect budget is spent.
            if message.contains("failed after") {
                self.fatalInputError = message
            }
        }
    }
}

extension StudioController: SampleBufferFrameDelegate {
    public nonisolated func videoSource(
        _ source: FFmpegRTSPVideoSource,
        didOutput sampleBuffer: CMSampleBuffer,
        mirrored: Bool
    ) {
        // Depth-1 slot already updated inside the source. Display link drains it.
        // Avoid MainActor Tasks here — that path melted the machine at 42161be.
        _ = sampleBuffer
        _ = mirrored
    }
}
