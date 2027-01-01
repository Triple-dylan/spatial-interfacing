import AppKit
import AVFoundation
import Combine
import Foundation
import QuartzCore
import SwiftUI

@MainActor
public final class StudioController: ObservableObject {
    @Published public var cameraName: String = "Camera"
    @Published public var devices: [AVCaptureDevice] = []
    @Published public var selectedDeviceID: String = ""
    @Published public var mirrored = true
    @Published public var showDebugJoints = false
    @Published public var showPerf = false
    @Published public var cameraAccess: CameraAccess = .notDetermined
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

    public let frameSource = AVCaptureFrameSource()
    public let pipeline = HandPosePipeline()
    public let pluckEngine = PluckEngine()
    public var session = StudioSession()

    public var previewLayer: AVCaptureVideoPreviewLayer? { frameSource.previewLayer }

    private var displayLink: CVDisplayLink?
    private var visionTimes: [Double] = []
    private var cameraFrameTimes: [TimeInterval] = []
    private var overlayFrameTimes: [TimeInterval] = []
    private var lastOverlayTime: TimeInterval = 0

    public init() {
        frameSource.delegate = self
        pipeline.onVisionMs = { [weak self] ms in
            Task { @MainActor in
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
            try frameSource.start()
            frameSource.setMirrored(mirrored)
            cameraName = frameSource.deviceName
            selectedDeviceID = frameSource.deviceID
            try pluckEngine.start()
            startDisplayLoop()
        } catch {
            if CameraPermission.currentAccess() != .authorized {
                cameraAccess = CameraPermission.currentAccess()
            }
        }
    }

    public func refreshDevices() {
        devices = AVCaptureFrameSource.availableDevices()
    }

    public func selectDevice(id: String) {
        guard let device = devices.first(where: { $0.uniqueID == id }) else { return }
        do {
            try frameSource.selectDevice(device)
            selectedDeviceID = id
            cameraName = device.localizedName
        } catch {
            StudioLogger.shared.logEvent("device_select_failed \(error.localizedDescription)")
        }
    }

    public func toggleMirror() {
        mirrored.toggle()
        frameSource.setMirrored(mirrored)
        pipeline.mirrored = mirrored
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
        }
        lastOverlayTime = now

        // Consume each tracking result exactly once.
        if let frame = pipeline.mailbox.consumeForGestures() {
            let events = session.process(frame)
            applySessionState()
            for event in events {
                StudioLogger.shared.logGesture(event)
                if case let .pluck(_, freq, _, _) = event {
                    pluckEngine.pluck(frequency: freq, detectedAt: now)
                }
            }
        } else if let peek = pipeline.mailbox.peek() {
            // Geometry for drawing only — do not re-run gestures.
            tracks = peek.tracks
        }

        updatePerf(now: now)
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
        // Prefer tracks from last processed frame via strings/windows path:
        if let peek = pipeline.mailbox.peek() {
            tracks = peek.tracks
        }
    }

    private func updatePerf(now: TimeInterval) {
        cameraFrameTimes = cameraFrameTimes.filter { now - $0 < 1.0 }
        let camFPS = Double(cameraFrameTimes.count)
        let overlayFPS = Double(overlayFrameTimes.count)
        let sorted = visionTimes.sorted()
        let p50 = percentile(sorted, 0.50)
        let p95 = percentile(sorted, 0.95)
        if showPerf {
            let pluck = pluckEngine.lastPluckLatencyMs.map { String(format: "%.1fms", $0) } ?? "n/a"
            perfText = String(
                format: "cam %.0f  vision p50 %.1f / p95 %.1f ms  overlay %.0f  pluck %@",
                camFPS, p50, p95, overlayFPS, pluck
            )
        }
        StudioLogger.shared.maybeWritePerf(
            cameraFPS: camFPS,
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
        pipeline.process(sampleBuffer: sampleBuffer, orientation: orientation)
        let t = CACurrentMediaTime()
        Task { @MainActor in
            self.cameraFrameTimes.append(t)
        }
    }

    public nonisolated func frameSource(_ source: FrameSource, didFail error: Error) {
        Task { @MainActor in
            StudioLogger.shared.logEvent("frame_source_error \(error.localizedDescription)")
        }
    }
}

