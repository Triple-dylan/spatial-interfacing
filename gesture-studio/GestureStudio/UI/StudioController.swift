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

    public let visionFrameSource = AVCaptureFrameSource()
    public let pipeline = HandPosePipeline()
    public let huskyHands = HuskyLensHandSource()
    public let videoSource = FFmpegRTSPVideoSource()
    public let pixelStore = PixelBufferStore()
    public let pluckEngine = PluckEngine()
    public var session = StudioSession()
    public var replaySource: JSONLReplaySource?

    public var previewLayer: AVCaptureVideoPreviewLayer? {
        inputMode == .faceTimeVision ? visionFrameSource.previewLayer : nil
    }

    public var showsPixelPreview: Bool {
        inputMode == .huskyLens || inputMode == .replay
    }

    private var displayLink: CVDisplayLink?
    private var visionTimes: [Double] = []
    private var cameraFrameTimes: [TimeInterval] = []
    private var keypointTimes: [TimeInterval] = []
    private var overlayFrameTimes: [TimeInterval] = []
    private var lastOverlayTime: TimeInterval = 0
    private var frameTimingMs: [Double] = []

    public init() {
        visionFrameSource.delegate = self
        videoSource.delegate = self
        videoSource.pixelDelegate = self
        pipeline.onVisionMs = { [weak self] ms in
            Task { @MainActor in
                self?.visionTimes.append(ms)
                if let self, self.visionTimes.count > 120 {
                    self.visionTimes.removeFirst(self.visionTimes.count - 120)
                }
            }
        }
        huskyHands.onKeypointMessage = { [weak self] in
            Task { @MainActor in
                let t = CACurrentMediaTime()
                self?.keypointTimes.append(t)
            }
        }
        huskyHands.onState = { [weak self] state in
            Task { @MainActor in
                self?.connectionStatus = state
            }
        }
        refreshDevices()
        cameraAccess = CameraPermission.currentAccess()
    }

    public func bootstrap() async {
        do {
            try pluckEngine.start()
        } catch {
            StudioLogger.shared.logEvent("audio_start_failed \(error.localizedDescription)")
        }
        startDisplayLoop()
        await startCurrentInput()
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
        connectionStatus = "stopped"
    }

    private func startCurrentInput() async {
        huskyHands.viewSize = session.viewSize
        huskyHands.mirrored = mirrored
        pipeline.mirrored = mirrored
        pipeline.viewSize = session.viewSize
        pixelStore.mirrored = mirrored

        switch inputMode {
        case .huskyLens:
            cameraAccess = .authorized // network camera; no AVCapture permission required
            cameraName = "HuskyLens 2"
            connectionStatus = "starting huskylens"
            huskyHands.start()
            do {
                try videoSource.start()
                videoSource.setMirrored(mirrored)
            } catch {
                connectionStatus = "video: \(error.localizedDescription)"
                StudioLogger.shared.logEvent("husky_video_failed \(error.localizedDescription)")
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
            // Prefer a bundled or user-provided fixtures path; create empty-safe default.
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
        let docs = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/GestureStudio/replay.jsonl")
        return docs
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
        pixelStore.mirrored = mirrored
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
            Task { @MainActor in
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

    private func activeMailbox() -> HandFrameMailbox {
        switch inputMode {
        case .huskyLens, .replay:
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
        keypointTimes = keypointTimes.filter { now - $0 < 1.0 }
        let camFPS = Double(cameraFrameTimes.count)
        let kpMsgs = Double(keypointTimes.count)
        let overlayFPS = Double(overlayFrameTimes.count)
        let sorted = visionTimes.sorted()
        let p50 = percentile(sorted, 0.50)
        let p95 = percentile(sorted, 0.95)
        let timingSorted = frameTimingMs.sorted()
        let frameP50 = percentile(timingSorted, 0.50)
        let frameP95 = percentile(timingSorted, 0.95)
        if showPerf {
            let pluck = pluckEngine.lastPluckLatencyMs.map { String(format: "%.1fms", $0) } ?? "n/a"
            perfText = String(
                format: "kp %.0f/s  video %.0f  frame p50 %.1f / p95 %.1f ms  overlay %.0f  vision p50 %.1f  pluck %@",
                kpMsgs, camFPS, frameP50, frameP95, overlayFPS, p50, pluck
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
            pluckLatencyMs: pluckEngine.lastPluckLatencyMs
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
        }
        let t = CACurrentMediaTime()
        Task { @MainActor in
            self.cameraFrameTimes.append(t)
        }
    }

    public nonisolated func frameSource(_ source: FrameSource, didFail error: Error) {
        Task { @MainActor in
            StudioLogger.shared.logEvent("frame_source_error \(error.localizedDescription)")
            self.connectionStatus = error.localizedDescription
        }
    }
}

extension StudioController: PixelBufferFrameDelegate {
    public nonisolated func videoSource(
        _ source: FFmpegRTSPVideoSource,
        didOutput pixelBuffer: CVPixelBuffer,
        mirrored: Bool
    ) {
        // Convert on the reader thread and hand the main actor an immutable, Sendable CGImage.
        let image = PixelBufferStore.makeImage(from: pixelBuffer)
        Task { @MainActor in
            self.pixelStore.mirrored = mirrored
            self.pixelStore.update(image: image)
        }
    }
}
