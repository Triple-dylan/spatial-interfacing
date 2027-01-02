import AppKit
import AVFoundation
import Combine
import CoreVideo
import Darwin
import Foundation
import QuartzCore
import SwiftUI

@MainActor
public final class StudioController: ObservableObject {
    @Published public var cameraName: String = "HuskyLens 2"
    @Published public var devices: [AVCaptureDevice] = []
    @Published public var selectedDeviceID: String = ""
    @Published public var inputMode: InputSourceMode = .huskyLensVision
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
    /// X-ray picture for each window id (the draft window uses -1).
    @Published public var xrayImages: [Int: CGImage] = [:]
    /// Changes with every new scanner picture; seeds the flicker.
    public var videoFlickerTick: UInt64 { lastXRayFrame }
    /// Face and body positions for the X-ray skeleton (view coordinates, smoothed, with fades).
    @Published public var anatomy: AnatomyFrame = .empty
    /// Which tracker the hands currently come from, in plain words.
    @Published public var trackingSource: String = ""
    /// The camera's own hand-result service, in plain words.
    @Published public var huskyHandStatus: String = ""
    @Published public var tool: BoardTool = .strings
    /// How the HuskyLens picture is turned; remembered between launches.
    @Published public private(set) var rotation: VideoRotation =
        VideoRotation(rawValue: UserDefaults.standard.integer(forKey: "videoRotation")) ?? .none
    /// Hand frames per second reaching the gestures (shown in debug view).
    @Published public var trackingFPS: Int = 0
    private var handFrameTimes: [CFTimeInterval] = []
    /// 0...1 fingertip-hold fill per button or delete handle.
    @Published public var dwellProgress: [String: Double] = [:]
    @Published public var fatalInputError: String?
    @Published public var singletonBlocked = false

    public let visionFrameSource = AVCaptureFrameSource()
    public let pipeline = HandPosePipeline()
    public let huskyHands = HuskyLensHandSource()
    public let videoSource = FFmpegRTSPVideoSource()
    public let pixelStore = SampleBufferStore()
    public let pluckEngine = PluckEngine()
    /// Newest camera frame from whichever source is running, for the X-ray view.
    public let latestFrame = LatestPixelBuffer()
    public let anatomyPipeline = AnatomyPipeline()
    private let anatomySmoother = AnatomySmoother()
    private var lastAnatomySerial: UInt64 = 0
    private var visionSeq: UInt64 = 0
    private var huskySeq: UInt64 = 0
    private var visionHandsAt: TimeInterval = 0
    private var huskyHandsAt: TimeInterval = 0
    private var lastStatusRefresh: TimeInterval = 0
    private var usingHuskyHands = false
    private let xrayRenderer = XRayRenderer()
    private var lastXRayFrame: UInt64 = 0
    private var lastXRayRects: [Int: CGRectLike] = [:]
    public var session = StudioSession()
    public var replaySource: JSONLReplaySource?
    public let singletonLock = FFmpegLifecycle.SingletonLock()

    public var previewLayer: AVCaptureVideoPreviewLayer? {
        inputMode == .faceTimeVision ? visionFrameSource.previewLayer : nil
    }

    public var showsPixelPreview: Bool {
        switch inputMode {
        case .huskyLensVision, .huskyLens, .replay, .devFile: return true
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
    private var bootstrapped = false
    private var didShutdown = false

    /// Coalesce CVDisplayLink → main: at most one pending tick.
    nonisolated(unsafe) private let tickPending = AtomicBool()
    /// Run the Mac's hand tracking on HuskyLens video frames (set from the main actor).
    nonisolated private let visionOnVideo = AtomicBool()
    /// One Vision request at a time; frames that arrive while it's busy are skipped.
    nonisolated private let visionBusy = AtomicBool()
    nonisolated private let visionQueue = DispatchQueue(label: "com.dylandahl.gesturestudio.vision", qos: .userInteractive)

    private var perfTimer: DispatchSourceTimer?
    private let perfQueue = DispatchQueue(label: "com.dylandahl.gesturestudio.perf")
    private var lastPhysicsTime: CFTimeInterval = 0
    private var stringsWereMoving = false
    private var cachedCPU: Double = 0
    private var cachedThreads: Int = 0
    private var cachedFFmpegChildren: Int = 0

    public init() {
        visionFrameSource.delegate = self
        videoSource.delegate = self
        videoSource.sampleDelegate = self
        // Called on the Vision queue, so it must not be main-actor code (same
        // trap as the perf timer).
        pipeline.onVisionMs = { @Sendable [weak self] ms in
            let owner = self
            DispatchQueue.main.async {
                guard let owner else { return }
                owner.visionTimes.append(ms)
                if owner.visionTimes.count > 120 {
                    owner.visionTimes.removeFirst(owner.visionTimes.count - 120)
                }
            }
        }
        refreshDevices()
        cameraAccess = CameraPermission.currentAccess()
    }

    /// Retry FaceTime permission after the user flips System Settings.
    /// Unlike `bootstrap()`, this still re-checks access once already bootstrapped.
    public func retryCameraAccess() async {
        guard !singletonBlocked else { return }
        guard !didShutdown else { return }
        cameraAccess = CameraPermission.currentAccess()
        if cameraAccess == .notDetermined {
            let ok = await CameraPermission.requestAccess()
            cameraAccess = ok ? .authorized : .denied
        } else {
            cameraAccess = CameraPermission.currentAccess()
        }
        guard cameraAccess == .authorized else { return }
        if bootstrapped {
            await startCurrentInput()
        } else {
            await bootstrap()
        }
    }

    /// Idempotent bootstrap — safe if `.task` / retry fire more than once.
    public func bootstrap() async {
        guard !bootstrapped else { return }
        guard !didShutdown else { return }

        if !RuntimeContext.isRunningTests {
            if !singletonLock.acquire() {
                singletonBlocked = true
                fatalInputError = "Another Gesture Studio instance is already running."
                connectionStatus = fatalInputError ?? "singleton lock failed"
                StudioLogger.shared.logEvent("singleton_lock_failed")
                bootstrapped = true
                return
            }
            // Kill only our previously recorded child — off the main actor.
            let recordURL = FFmpegLifecycle.defaultChildRecordURL
            let killed = await Task.detached(priority: .utility) {
                FFmpegLifecycle.killRecordedChild(recordURL: recordURL, signal: SIGKILL)
            }.value
            if let killed {
                StudioLogger.shared.logEvent("killed_recorded_ffmpeg pid=\(killed)")
            }
        }

        do {
            try pluckEngine.start()
        } catch {
            StudioLogger.shared.logEvent("audio_start_failed \(error.localizedDescription)")
        }
        startDisplayLoop()
        startPerfSampler()
        bootstrapped = true
        await startCurrentInput()
    }

    public func shutdown() {
        guard !didShutdown else { return }
        didShutdown = true
        stopDisplayLoop()
        stopPerfSampler()
        stopCurrentInput()
        // Wait for ffmpeg to die before releasing the singleton lock.
        videoSource.stopAndWaitForChild()
        singletonLock.release()
        bootstrapped = false
    }

    public func setInputMode(_ mode: InputSourceMode) {
        guard !singletonBlocked else { return }
        guard mode != inputMode else { return }
        stopCurrentInput()
        inputMode = mode
        Task { await startCurrentInput() }
    }

    private func stopCurrentInput() {
        visionOnVideo.set(false)
        visionFrameSource.stop()
        videoSource.stop()
        huskyHands.stop()
        replaySource?.stop()
        pipeline.reset()
        pixelStore.clear()
        latestFrame.clear()
        anatomyPipeline.reset()
        anatomySmoother.reset()
        anatomy = .empty
        xrayImages = [:]
        connectionStatus = "stopped"
    }

    private func startCurrentInput() async {
        guard !singletonBlocked else { return }
        fatalInputError = nil
        huskyHands.viewSize = session.viewSize
        huskyHands.mirrored = mirrored
        pipeline.mirrored = mirrored
        pipeline.viewSize = session.viewSize
        pixelStore.setMirrored(mirrored)
        videoSource.setRotation(rotation)
        huskyHands.rotation = rotation

        visionOnVideo.set(inputMode == .huskyLensVision)
        switch inputMode {
        case .huskyLensVision:
            cameraAccess = .authorized
            cameraName = "HuskyLens 2"
            connectionStatus = "starting huskylens video"
            videoSource.setInput(.rtsp(FFmpegRTSPVideoSource.defaultURL))
            // The camera's own hand results run alongside Mac tracking on its video.
            huskyHands.start()
            do {
                try videoSource.start()
                videoSource.setMirrored(mirrored)
            } catch {
                fatalInputError = error.localizedDescription
                connectionStatus = "video: \(error.localizedDescription)"
                StudioLogger.shared.logEvent("husky_video_failed \(error.localizedDescription)")
            }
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

    /// Turn the camera picture another 90° clockwise (and its hand points with it).
    public func rotateVideo() {
        rotation = rotation.next
        UserDefaults.standard.set(rotation.rawValue, forKey: "videoRotation")
        guard showsPixelPreview, bootstrapped else { return }
        stopCurrentInput()
        Task { await startCurrentInput() }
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

    // MARK: - Display link (coalesced)

    private func startDisplayLoop() {
        guard displayLink == nil else { return }
        var link: CVDisplayLink?
        CVDisplayLinkCreateWithActiveCGDisplays(&link)
        guard let link else { return }
        displayLink = link
        let callback: CVDisplayLinkOutputCallback = { _, _, _, _, _, context -> CVReturn in
            let controller = Unmanaged<StudioController>.fromOpaque(context!).takeUnretainedValue()
            if controller.tickPending.testAndSet() {
                DispatchQueue.main.async {
                    controller.tickPending.clear()
                    controller.tickOverlay()
                }
            }
            return kCVReturnSuccess
        }
        CVDisplayLinkSetOutputCallback(link, callback, Unmanaged.passUnretained(self).toOpaque())
        CVDisplayLinkStart(link)
    }

    private func stopDisplayLoop() {
        if let displayLink {
            CVDisplayLinkStop(displayLink)
        }
        displayLink = nil
        tickPending.clear()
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

        if showsPixelPreview, let sample = videoSource.takeLatestSample() {
            if let pixelBuffer = CMSampleBufferGetImageBuffer(sample) {
                latestFrame.store(pixelBuffer)
                anatomyPipeline.submit(pixelBuffer, timestamp: now)
            }
            pixelStore.enqueue(sample)
            videoFrameCounter &+= 1
            cameraFrameTimes.append(now)
        }

        if inputMode == .huskyLensVision {
            if let hint = videoSource.setupHint {
                if connectionStatus != hint { connectionStatus = hint }
            } else if let err = videoSource.lastError {
                if err.contains("failed after") { fatalInputError = err }
                if connectionStatus != err { connectionStatus = err }
            } else if connectionStatus != "connected" {
                connectionStatus = "connected"
            }
        } else if inputMode == .huskyLens || inputMode == .devFile {
            let status = huskyHands.currentStatus()
            if inputMode == .huskyLens, let hint = videoSource.setupHint {
                // Camera stream is off or unreachable: keep the fix on screen.
                if connectionStatus != hint { connectionStatus = hint }
            } else if status != connectionStatus,
               fatalInputError == nil,
               videoSource.lastError == nil {
                connectionStatus = status
            }
            if let err = videoSource.lastError, status.contains("failed after") || err.contains("failed after") {
                fatalInputError = err
                connectionStatus = err
            }
            if status.contains("failed after") {
                fatalInputError = status
            }
        }

        // Strings keep vibrating between hand frames.
        let physicsDt = lastPhysicsTime > 0 ? min(now - lastPhysicsTime, 0.05) : 0
        lastPhysicsTime = now
        var stringsMoving = false
        if physicsDt > 0 {
            session.strings.stepPhysics(dt: physicsDt)
            stringsMoving = session.strings.strings.contains {
                !$0.vibration.isResting || $0.flash > 0 || $0.notePop > 0
            }
        }

        noteHandFreshness(now: now)
        let mailbox = activeMailbox()
        if let frame = mailbox.consumeForGestures() {
            handFrameTimes.append(now)
            let events = session.process(frame)
            applySessionState()
            for event in events {
                StudioLogger.shared.logGesture(event)
                if case let .pluck(_, freq, _, _, velocity) = event {
                    pluckEngine.pluck(frequency: freq, velocity: velocity, detectedAt: now)
                }
            }
        } else {
            if let peek = mailbox.peek() {
                tracks = peek.tracks
            }
            if stringsMoving || stringsWereMoving {
                strings = session.strings.strings
            }
        }
        stringsWereMoving = stringsMoving

        handFrameTimes.removeAll { now - $0 > 1.0 }
        if handFrameTimes.count != trackingFPS { trackingFPS = handFrameTimes.count }

        updateXRay()
        updatePerfHUD(now: now)
    }

    /// Re-render X-ray windows when a new camera frame arrives or a window moves.
    private func updateXRay() {
        var rects: [Int: CGRectLike] = [:]
        for window in session.windows.windows {
            rects[window.id] = window.rect
        }
        if let draft = session.windows.draft {
            rects[-1] = draft.rect
        }
        anatomyPipeline.enabled.set(!rects.isEmpty)
        guard !rects.isEmpty else {
            if !xrayImages.isEmpty { xrayImages = [:] }
            if !anatomy.isEmpty {
                anatomy = .empty
                anatomySmoother.reset()
            }
            lastXRayRects = [:]
            return
        }
        updateAnatomy()
        guard let latest = latestFrame.latest() else { return }
        let (pixelBuffer, frameNumber) = latest
        guard frameNumber != lastXRayFrame || rects != lastXRayRects else { return }
        lastXRayFrame = frameNumber
        lastXRayRects = rects
        var images: [Int: CGImage] = [:]
        for (id, rect) in rects {
            if let image = xrayRenderer.render(
                pixelBuffer: pixelBuffer,
                windowRect: rect,
                viewSize: session.viewSize,
                mirrored: mirrored
            ) {
                images[id] = image
            }
        }
        xrayImages = images
    }

    /// Pick up Vision's newest face and body result, smooth it, and apply fades.
    private func updateAnatomy() {
        if let obs = anatomyPipeline.take(), obs.serial != lastAnatomySerial {
            lastAnatomySerial = obs.serial
            let mapped = AnatomyMapping.frame(obs, viewSize: session.viewSize, mirrored: mirrored)
            _ = anatomySmoother.smooth(mapped, t: obs.timestamp)
        }
        let next = anatomySmoother.current(t: CACurrentMediaTime())
        if next != anatomy { anatomy = next }
    }

    private func activeMailbox() -> HandFrameMailbox {
        switch inputMode {
        case .huskyLens, .replay, .devFile:
            return huskyHands.mailbox
        case .faceTimeVision:
            return pipeline.mailbox
        case .huskyLensVision:
            return usingHuskyHands ? huskyHands.mailbox : pipeline.mailbox
        }
    }

    /// Track when each tracker last saw a hand, pick which one drives gestures,
    /// and refresh the on-screen status a few times a second.
    private func noteHandFreshness(now: TimeInterval) {
        if let f = pipeline.mailbox.peek(), f.sequence != visionSeq {
            visionSeq = f.sequence
            if !f.tracks.isEmpty { visionHandsAt = now }
        }
        if let f = huskyHands.mailbox.peek(), f.sequence != huskySeq {
            huskySeq = f.sequence
            if !f.tracks.isEmpty { huskyHandsAt = now }
        }
        if inputMode == .huskyLensVision {
            usingHuskyHands = HandSourceChoice.useHusky(
                now: now, visionHandsAt: visionHandsAt, huskyHandsAt: huskyHandsAt, currentlyHusky: usingHuskyHands
            )
        }
        guard now - lastStatusRefresh > 0.25 else { return }
        lastStatusRefresh = now
        let source: String
        switch inputMode {
        case .faceTimeVision:
            source = now - visionHandsAt < 0.5 ? "Hands: Mac tracking" : "Hands: none in view"
        case .huskyLens:
            source = now - huskyHandsAt < 0.5 ? "Hands: HuskyLens tracking" : "Hands: none in view"
        case .huskyLensVision:
            if now - visionHandsAt < 0.5 || now - huskyHandsAt < 0.5 {
                source = usingHuskyHands ? "Hands: HuskyLens tracking" : "Hands: Mac tracking on HuskyLens video"
            } else {
                source = "Hands: none in view"
            }
        case .replay, .devFile:
            source = ""
        }
        if source != trackingSource { trackingSource = source }
        let husky = (inputMode == .huskyLens || inputMode == .huskyLensVision) ? huskyHands.handStatusLine(now: now) : ""
        if husky != huskyHandStatus { huskyHandStatus = husky }
    }

    public func selectTool(_ tool: BoardTool) {
        apply(session.perform(.selectTool(tool)))
    }

    public func clearBoard() {
        apply(session.perform(.clearBoard))
    }

    /// Mouse click on a button or delete handle.
    public func perform(_ action: BoardTarget.Action) {
        apply(session.perform(action))
    }

    private func apply(_ events: [GestureEvent]) {
        for event in events { StudioLogger.shared.logGesture(event) }
        applySessionState()
    }

    private func applySessionState() {
        tool = session.tool
        dwellProgress = session.dwell.progress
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

    // MARK: - Perf (background, every 2s)

    private func startPerfSampler() {
        stopPerfSampler()
        let timer = DispatchSource.makeTimerSource(queue: perfQueue)
        timer.schedule(deadline: .now() + 2.0, repeating: 2.0)
        // @Sendable keeps this handler off the main actor. Without it, Swift 6
        // treats the closure as main-actor code (it is written inside a
        // @MainActor class), and running it on perfQueue traps the app with
        // EXC_BREAKPOINT on the first tick, about 2 seconds after launch.
        timer.setEventHandler { @Sendable [weak self] in
            let cpu = ProcessMetrics.appCPUPercent()
            let threads = ProcessMetrics.threadCount()
            let kids = FFmpegLifecycle.recordedChildAliveCount()
            let owner = self
            DispatchQueue.main.async {
                guard let owner else { return }
                owner.cachedCPU = cpu
                owner.cachedThreads = threads
                owner.cachedFFmpegChildren = kids
                owner.writePerfSample()
            }
        }
        timer.resume()
        perfTimer = timer
    }

    private func stopPerfSampler() {
        perfTimer?.cancel()
        perfTimer = nil
    }

    private func updatePerfHUD(now: TimeInterval) {
        cameraFrameTimes = cameraFrameTimes.filter { now - $0 < 1.0 }
        let camFPS = Double(cameraFrameTimes.count)
        let kpMsgs: Double
        switch inputMode {
        case .huskyLens, .replay, .devFile:
            kpMsgs = huskyHands.keypointMessagesPerSecond(now: now)
        case .faceTimeVision, .huskyLensVision:
            kpMsgs = 0
        }
        let frameP50 = percentile(frameTimingMs.sorted(), 0.50)
        if showPerf {
            let pluck = pluckEngine.lastPluckLatencyMs.map { String(format: "%.1fms", $0) } ?? "n/a"
            perfText = String(
                format: "kp %.0f/s  video %.0f  cpu %.0f%%  thr %d  ffmpeg %d  frame p50 %.1f  pluck %@",
                kpMsgs, camFPS, cachedCPU, cachedThreads, cachedFFmpegChildren, frameP50, pluck
            )
        }
    }

    private func writePerfSample() {
        let now = CACurrentMediaTime()
        cameraFrameTimes = cameraFrameTimes.filter { now - $0 < 1.0 }
        let camFPS = Double(cameraFrameTimes.count)
        let kpMsgs: Double
        switch inputMode {
        case .huskyLens, .replay, .devFile:
            kpMsgs = huskyHands.keypointMessagesPerSecond(now: now)
        case .faceTimeVision, .huskyLensVision:
            kpMsgs = 0
        }
        let overlayFPS = Double(overlayFrameTimes.filter { now - $0 < 1.0 }.count)
        let sorted = visionTimes.sorted()
        let timingSorted = frameTimingMs.sorted()
        StudioLogger.shared.maybeWritePerf(
            keypointMsgsPerSec: kpMsgs,
            cameraFPS: camFPS,
            frameTimingP50: percentile(timingSorted, 0.50),
            frameTimingP95: percentile(timingSorted, 0.95),
            visionP50: percentile(sorted, 0.50),
            visionP95: percentile(sorted, 0.95),
            overlayFPS: overlayFPS,
            pluckLatencyMs: pluckEngine.lastPluckLatencyMs,
            appCPUPercent: cachedCPU,
            threadCount: cachedThreads,
            ffmpegChildCount: cachedFFmpegChildren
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
        if source is AVCaptureFrameSource {
            if let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
                latestFrame.store(pixelBuffer)
                anatomyPipeline.submit(pixelBuffer, timestamp: CACurrentMediaTime())
            }
            pipeline.process(sampleBuffer: sampleBuffer, orientation: orientation)
            let t = CACurrentMediaTime()
            DispatchQueue.main.async {
                self.cameraFrameTimes.append(t)
            }
        }
    }

    public nonisolated func frameSource(_ source: FrameSource, didFail error: Error) {
        let message = error.localizedDescription
        DispatchQueue.main.async {
            StudioLogger.shared.logEvent("frame_source_error \(message)")
            self.connectionStatus = message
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
        _ = mirrored
        guard visionOnVideo.isSet else { return }
        // Keep latency low: skip this frame if the last one is still being analysed.
        guard visionBusy.testAndSet() else { return }
        let pipeline = self.pipeline
        let busy = visionBusy
        nonisolated(unsafe) let frame = sampleBuffer
        visionQueue.async {
            pipeline.process(sampleBuffer: frame, orientation: .up)
            busy.clear()
        }
    }
}
