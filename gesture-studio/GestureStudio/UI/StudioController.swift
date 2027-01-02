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
    /// The how-to-play card is open.
    @Published public var showHelp = false
    /// A string is being moved (shows the trash corner).
    @Published public var editingString = false
    /// Learning your reach for Control mode, and which target (0…3) is showing.
    @Published public var calibrating = false
    @Published public var calibrationStep = 0
    @Published public var hasCalibration = false
    /// Hold Right Option to dictate anywhere, or say a command.
    public let dictation = DictationService()
    /// The window is closed; the app keeps running in the menu bar with the camera off.
    @Published public private(set) var windowHidden = false
    /// Set by the app to open the update check.
    public var onCheckForUpdates: (@MainActor () -> Void)?
    public var appVersion: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }
    @Published public var liveNote = ""
    @Published public var scaleName: ScaleName = .pentatonic
    /// What the strings sound like; remembered between launches.
    @Published public private(set) var instrument: Instrument =
        Instrument(rawValue: UserDefaults.standard.string(forKey: "instrument") ?? "") ?? .default
    @Published public var tracks: [HandTrack] = []
    @Published public var strings: [HarpString] = []
    @Published public var trashHot = false
    @Published public var draftString: StringDraft?
    @Published public var perfText = ""
    /// Which tracker the hands currently come from, in plain words.
    @Published public var trackingSource: String = ""
    /// The camera's own hand-result service, in plain words.
    @Published public var huskyHandStatus: String = ""
    /// How the HuskyLens picture is turned; remembered between launches.
    @Published public private(set) var rotation: VideoRotation =
        VideoRotation(rawValue: UserDefaults.standard.integer(forKey: "videoRotation")) ?? .none
    /// Hand frames per second reaching the gestures (shown in debug view).
    @Published public var trackingFPS: Int = 0
    private var handFrameTimes: [CFTimeInterval] = []
    /// 0...1 fingertip-hold fill per button or delete handle.
    @Published public var dwellProgress: [String: Double] = [:]
    /// X-ray window on screen, where it is, and its latest picture.
    @Published public var xrayOpen = false
    @Published public var xrayRect = CGRectLike(x: 0, y: 0, w: 0, h: 0)
    @Published public var xrayCloseHandle = CGRectLike(x: 0, y: 0, w: 0, h: 0)
    @Published public var xrayGrabbed = false
    @Published public var xrayImage: CGImage?
    /// Shown inside the window while no body is found.
    @Published public var xrayHint = ""
    /// Short note after throwing a window to the wall (cleared after a few seconds).
    @Published public var wallNote = ""
    private var wallNoteUntil: TimeInterval = 0
    private lazy var windowMover = WindowMover()
    /// Control mode: your hand is driving the Mac's cursor (the app shrinks to a corner).
    @Published public var cursorMode = false
    public var mode: AppMode { cursorMode ? .control : .studio }
    /// 0…1 while a peace sign is held to switch modes, and where the hand is.
    @Published public var modeSwitchProgress = 0.0
    @Published public var modeSwitchPoint: Vec2?
    private var hotkeyMonitors: [Any] = []
    /// When the cursor's target last moved (for smooth drawing between camera frames).
    private var lastCursorFrameTime: CFTimeInterval = 0
    private lazy var cursorDriver = CursorDriver()
    private lazy var wallAnimator = WallAnimator()
    private var held: GrabbedWindow?
    private var grabStart = Vec2.zero
    private var lastWallDirectionCheck: TimeInterval = 0
    private var savedWindowFrame: NSRect?
    @Published public var fatalInputError: String?
    @Published public var singletonBlocked = false

    public let visionFrameSource = AVCaptureFrameSource()
    public let pipeline = HandPosePipeline()
    public let huskyHands = HuskyLensHandSource()
    public let videoSource = FFmpegRTSPVideoSource()
    public let pixelStore = SampleBufferStore()
    public let pluckEngine = PluckEngine(
        instrument: Instrument(rawValue: UserDefaults.standard.string(forKey: "instrument") ?? "") ?? .default
    )
    public let xrayPipeline = BodyXRayPipeline()
    private let xrayCompositor = XRayCompositor.bundled()
    private let xraySmoother = LandmarkSmoother()
    nonisolated private let xrayActive = AtomicBool()
    nonisolated private let xrayRenderBusy = AtomicBool()
    private let xrayRenderQueue = DispatchQueue(label: "com.dylandahl.gesturestudio.xray-render", qos: .userInitiated)
    private var xraySeenSeq: UInt64 = 0
    private var lastXRayRender: TimeInterval = 0
    private var xrayBodySeenAt: TimeInterval = 0
    private var xrayOpenedAt: TimeInterval = 0
    private var xrayLastSmoothed: (points: [String: Vec2], presence: [String: Double]) = ([:], [:])
    private var visionSeq: UInt64 = 0
    private var huskySeq: UInt64 = 0
    private var visionHandsAt: TimeInterval = 0
    private var huskyHandsAt: TimeInterval = 0
    private var lastStatusRefresh: TimeInterval = 0
    private var usingHuskyHands = false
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
        session.instrument = instrument
        if let data = UserDefaults.standard.data(forKey: "cursorCalibration"),
           let cal = try? JSONDecoder().decode(CursorCalibration.self, from: data) {
            session.cursor.calibration = cal
            hasCalibration = true
        }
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
                fatalInputError = "Another Spatial Interface instance is already running."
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
        installModeHotkey()
        dictation.onCommand = { [weak self] cmd in self?.run(cmd) }
        dictation.install()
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
            if session.cursorMode { lastCursorFrameTime = CACurrentMediaTime() }
            applySessionState()
            for event in events {
                StudioLogger.shared.logGesture(event)
                if case let .pluck(_, freq, _, _, velocity) = event {
                    pluckEngine.pluck(frequency: freq, velocity: velocity, detectedAt: now)
                }
                if case let .instrumentChanged(i) = event { applyInstrument(i) }
                if case let .wall(g) = event { performWall(g) }
                handleCursorEvent(event)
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

        updateXRay(now: now)
        if !wallNote.isEmpty, now > wallNoteUntil { wallNote = "" }
        if now - lastWallDirectionCheck > 2, !RuntimeContext.isRunningTests {
            lastWallDirectionCheck = now
            refreshWallDirection()
        }
        if session.calibrating != nil { drawCalibration() }
        if session.cursorMode, session.calibrating == nil, !RuntimeContext.isRunningTests, let target = session.cursor.target {
            cursorDriver.glide(toward: target, velocity: session.cursor.velocity,
                               ageSeconds: CACurrentMediaTime() - lastCursorFrameTime)
            if let p = cursorDriver.position {
                wallAnimator.showCursorRing(at: p, pressed: cursorDriver.isPressed, primaryHeight: windowMover.primaryHeight)
            }
        }
        let progress = session.modeSwitch.progress
        if abs(progress - modeSwitchProgress) > 0.01 { modeSwitchProgress = progress }
        if session.modeSwitch.progressPoint != modeSwitchPoint { modeSwitchPoint = session.modeSwitch.progressPoint }

        handFrameTimes.removeAll { now - $0 > 1.0 }
        if handFrameTimes.count != trackingFPS { trackingFPS = handFrameTimes.count }

        updatePerfHUD(now: now)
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

    public func clearBoard() {
        apply(session.perform(.clearBoard))
    }

    /// Mouse click on a button or delete handle.
    public func perform(_ action: BoardTarget.Action) {
        apply(session.perform(action))
    }

    private func apply(_ events: [GestureEvent]) {
        for event in events {
            StudioLogger.shared.logGesture(event)
            if case let .instrumentChanged(i) = event { applyInstrument(i) }
            if case let .wall(g) = event { performWall(g) }
            handleCursorEvent(event)
        }
        applySessionState()
    }

    private func handleCursorEvent(_ event: GestureEvent) {
        switch event {
        case let .grabWindow(g):
            guard !RuntimeContext.isRunningTests else { return }
            handleGrab(g)
        case let .mouse(m):
            guard !RuntimeContext.isRunningTests else { return }
            cursorDriver.perform(m)
        case let .cursorMode(on):
            setCursorMode(on)
        case let .calibrated(cal):
            if let data = try? JSONEncoder().encode(cal) { UserDefaults.standard.set(data, forKey: "cursorCalibration") }
            finishCalibrationUI(note: "Calibrated: the cursor now matches your reach")
        case .calibrationFailed:
            finishCalibrationUI(note: "Those four points didn't make a usable shape; try calibrating again")
        default:
            break
        }
    }

    /// Turn the hand cursor on or off. On: the app shrinks to a small window in the
    /// bottom-right corner that stays on top, so you can see and point at the rest.
    private func setCursorMode(_ on: Bool) {
        cursorMode = on
        guard !RuntimeContext.isRunningTests else { return }
        session.cursor.screen = CursorDriver.screenSize
        if on, !WindowMover.hasPermission(prompt: true) {
            wallNote = "Allow Spatial Interface under System Settings › Privacy & Security › Accessibility so it can move the cursor"
            wallNoteUntil = CACurrentMediaTime() + 6
        }
        if !on {
            if session.calibrating != nil { cancelCalibration() }
            cursorDriver.release()
            wallAnimator.hideCursorRing()
            if held != nil {
                held = nil
                wallAnimator.drop()
            }
        }
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return }
        if on {
            savedWindowFrame = window.frame
            let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? .zero
            let size = NSSize(width: 360, height: 225)
            window.contentMinSize = NSSize(width: 280, height: 170)
            window.level = .floating
            window.collectionBehavior.insert(.canJoinAllSpaces)
            window.setFrame(NSRect(x: visible.maxX - size.width - 16, y: visible.minY + 16, width: size.width, height: size.height),
                            display: true, animate: true)
        } else {
            window.level = .normal
            window.collectionBehavior.remove(.canJoinAllSpaces)
            if let f = savedWindowFrame { window.setFrame(f, display: true, animate: true) }
            savedWindowFrame = nil
        }
    }

    /// Something you said, like "control mode" or "switch to electric".
    public func run(_ cmd: VoiceCommand) {
        switch cmd {
        case let .mode(m): setMode(m)
        case .clearBoard: clearBoard()
        case let .instrument(i): perform(.selectInstrument(i))
        case .toggleXRay: perform(.toggleXRay)
        case .throwToWall: performWall(.throwToWall)
        case .bringBack: performWall(.bringBack)
        case .calibrate: startCalibration()
        }
    }

    /// The window was closed: stop the camera but keep running in the menu bar
    /// (dictation and voice commands keep working).
    public func pauseForHiddenWindow() {
        guard bootstrapped, !windowHidden, !didShutdown else { return }
        windowHidden = true
        if cursorMode { setMode(.studio) }
        stopCurrentInput()
    }

    public func resumeForShownWindow() {
        guard windowHidden, !didShutdown else { return }
        windowHidden = false
        Task { await startCurrentInput() }
    }

    /// Point at four targets near the screen corners so the cursor matches your reach.
    public func startCalibration() {
        if !cursorMode { setMode(.control) }
        session.calibrating = CalibrationRun()
        calibrating = true
        calibrationStep = 0
        wallNote = "Point at each glowing target and hold still for a second"
        wallNoteUntil = CACurrentMediaTime() + 4
    }

    public func cancelCalibration() {
        session.calibrating = nil
        finishCalibrationUI(note: "")
    }

    /// Forget your reach and go back to the standard mapping.
    public func resetCalibration() {
        session.cursor.calibration = nil
        UserDefaults.standard.removeObject(forKey: "cursorCalibration")
        hasCalibration = false
    }

    private func finishCalibrationUI(note: String) {
        calibrating = false
        hasCalibration = session.cursor.calibration != nil
        if !RuntimeContext.isRunningTests { wallAnimator.hideCalibrationTarget() }
        if !note.isEmpty {
            wallNote = note
            wallNoteUntil = CACurrentMediaTime() + 4
        }
    }

    private func drawCalibration() {
        guard let run = session.calibrating else { return }
        if run.step != calibrationStep { calibrationStep = run.step }
        guard !RuntimeContext.isRunningTests, run.step < 4 else { return }
        let t = CursorCalibration.targets()[run.step]
        let b = CGDisplayBounds(CGMainDisplayID())
        let p = CGPoint(x: b.minX + CGFloat(t.x) * b.width, y: b.minY + CGFloat(t.y) * b.height)
        wallAnimator.showCalibrationTarget(at: p, step: run.step, progress: run.progress, primaryHeight: windowMover.primaryHeight)
    }

    /// Switch between Studio and Control (menu bar, ⌃⌥M, the mode button, or a held peace sign).
    public func toggleMode() {
        apply(session.perform(.toggleCursor))
    }

    public func setMode(_ m: AppMode) {
        if m != mode { toggleMode() }
    }

    /// Kept for the small window's button.
    public func stopCursor() { setMode(.studio) }

    /// ⌃⌥M switches modes from anywhere (other apps need the Accessibility permission).
    private func installModeHotkey() {
        guard hotkeyMonitors.isEmpty, !RuntimeContext.isRunningTests else { return }
        let isHotkey: @Sendable (NSEvent) -> Bool = { e in
            e.keyCode == 46 && e.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.control, .option]
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            guard isHotkey(e) else { return }
            MainActor.assumeIsolated { self?.toggleMode() }
        }) { hotkeyMonitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            guard isHotkey(e) else { return e }
            MainActor.assumeIsolated { self?.toggleMode() }
            return nil
        }) { hotkeyMonitors.append(l) }
    }

    /// Throw the window you were using onto the projector, or bring it back (W / B keys).
    public func performWall(_ g: WallGesture) {
        guard !RuntimeContext.isRunningTests else { return }
        switch g {
        case .throwToWall:
            handleGrab(.grab(at: .zero))
            if held != nil { handleGrab(.throwToWall) }
        case .bringBack:
            handleGrab(.pullBack)
        }
    }

    private func note(_ text: String, seconds: Double = 4) {
        StudioLogger.shared.logEvent("wall_note \(text)")
        wallNote = text
        wallNoteUntil = CACurrentMediaTime() + seconds
    }

    /// Fist grabs a window into a glowing card, a flick throws it onto the wall,
    /// an open palm pushed at the camera pulls it back.
    private func handleGrab(_ g: GrabEvent) {
        switch g {
        case let .grab(at):
            guard windowMover.wallScreen() != nil else {
                note("Connect a projector or second screen to throw windows onto the wall")
                return
            }
            guard WindowMover.hasPermission(prompt: true) else {
                note("Allow Spatial Interface under System Settings › Privacy & Security › Accessibility, then try again", seconds: 6)
                return
            }
            let target: GrabbedWindow?
            if cursorMode, let p = cursorDriver.position {
                target = windowMover.window(at: p)
            } else {
                target = windowMover.frontWindow()
            }
            guard let target else {
                note(cursorMode ? "Point at a window, then make a fist to grab it" : "Click the window you want to throw (like YouTube), then make a fist")
                return
            }
            held = target
            grabStart = at
            wallAnimator.lift(target, primaryHeight: windowMover.primaryHeight)
        case let .move(to):
            guard held != nil else { return }
            wallAnimator.follow(delta: to - grabStart)
        case .drop:
            held = nil
            wallAnimator.drop()
        case .throwToWall:
            guard let h = held, let wall = windowMover.wallScreen() else { return }
            held = nil
            wallAnimator.throwCard(toWall: wall.visible) { [weak self] in
                guard let self else { return }
                self.note(self.windowMover.send(h))
            }
        case .pullBack:
            guard let thrown = windowMover.thrownWindow(), let wall = windowMover.wallScreen() else {
                note("Nothing on the wall to bring back")
                return
            }
            wallAnimator.pullBack(thrown.grabbed, from: wall.visible, to: thrown.home, primaryHeight: windowMover.primaryHeight) { [weak self] in
                guard let self else { return }
                self.note(self.windowMover.bringBack())
            }
        }
    }

    /// Which way the projector lies from the main screen, in camera-picture directions.
    private func refreshWallDirection() {
        guard let main = windowMover.mainScreen(), let wall = windowMover.wallScreen() else {
            session.wallDirection = .zero
            return
        }
        // Cocoa y points up; the picture's y points down.
        session.wallDirection = Vec2((wall.frame.x + wall.frame.w / 2) - (main.frame.x + main.frame.w / 2),
                                     -((wall.frame.y + wall.frame.h / 2) - (main.frame.y + main.frame.h / 2)))
    }

    private func applyInstrument(_ i: Instrument) {
        pluckEngine.setInstrument(i)
        instrument = i
        UserDefaults.standard.set(i.rawValue, forKey: "instrument")
    }

    private func applySessionState() {
        dwellProgress = session.dwell.progress
        strings = session.strings.strings
        trashHot = session.strings.trashHot
        draftString = session.strings.draft
        let editing = session.strings.edit != nil
        if editing != editingString { editingString = editing }
        liveNote = session.strings.liveNote
        hintVisible = session.strings.hintVisible
        syncXRayWindow()
        tracks = session.handTracker.tracks
        if let peek = activeMailbox().peek() {
            tracks = peek.tracks
        }
    }

    // MARK: - X-ray

    private func syncXRayWindow() {
        let w = session.xray
        if w.isOpen != xrayOpen {
            xrayOpen = w.isOpen
            xrayActive.set(w.isOpen)
            if w.isOpen {
                xrayOpenedAt = CACurrentMediaTime()
                xrayHint = ""
            } else {
                xrayImage = nil
                xraySmoother.reset()
                xrayPipeline.reset()
                xrayLastSmoothed = ([:], [:])
                xraySeenSeq = 0
            }
        }
        if w.rect != xrayRect { xrayRect = w.rect }
        if w.closeHandle != xrayCloseHandle { xrayCloseHandle = w.closeHandle }
        let grabbed = w.grab != nil
        if grabbed != xrayGrabbed { xrayGrabbed = grabbed }
    }

    /// Fit the bones to the newest face, body and hand points, and draw the window.
    private func updateXRay(now: TimeInterval) {
        guard session.xray.isOpen else { return }
        guard let compositor = xrayCompositor else {
            if xrayHint.isEmpty { xrayHint = "X-ray pictures are missing from this build." }
            return
        }
        // About 30 pictures a second is plenty and keeps the fan quiet.
        guard now - lastXRayRender >= 1.0 / 30.0 else { return }
        let viewSize = session.viewSize
        let snap = xrayPipeline.snapshot()
        if let snap, snap.1 != xraySeenSeq {
            xraySeenSeq = snap.1
            xrayLastSmoothed = xraySmoother.update(snap.0.viewPoints(viewSize: viewSize, mirrored: mirrored), t: now)
        }
        let smoothed = xrayLastSmoothed
        let hands = tracks.filter { $0.missingMs < 300 }
        let body = BodyLandmarks(
            points: smoothed.points,
            presence: smoothed.presence,
            hands: hands.map { $0.hand.joints },
            handPresence: hands.map { max(0, 1 - $0.missingMs / 300) }
        )
        if !body.points.isEmpty || !body.hands.isEmpty { xrayBodySeenAt = now }
        let hint: String
        if snap == nil {
            hint = now - xrayOpenedAt > 2 ? "Waiting for the camera…" : ""
        } else if now - xrayBodySeenAt > 1.0 {
            hint = "Step in front of the camera so I can see you"
        } else {
            hint = ""
        }
        if hint != xrayHint { xrayHint = hint }

        let bones = SkeletonRig.place(body, atlas: compositor.atlas, viewSize: viewSize, previewMirrored: mirrored)
        guard xrayRenderBusy.testAndSet() else { return }
        lastXRayRender = now
        let backing = Double(NSScreen.main?.backingScaleFactor ?? 2)
        let box = session.xray.rect
        let scale = min(backing, 1400 / max(1, box.h))
        let input = XRayRenderInput(
            camera: snap?.0.pixelBuffer,
            videoSize: snap?.0.videoSize ?? viewSize,
            personMask: snap?.0.personMask,
            bones: bones,
            box: box,
            viewSize: viewSize,
            mirrored: mirrored,
            scale: scale,
            time: now
        )
        let busy = xrayRenderBusy
        xrayRenderQueue.async { [weak self] in
            nonisolated(unsafe) let image = compositor.render(input)
            let owner = self
            DispatchQueue.main.async {
                busy.clear()
                guard let owner, owner.session.xray.isOpen else { return }
                owner.xrayImage = image
            }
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
            if xrayActive.isSet { xrayPipeline.submit(sampleBuffer, orientation: orientation) }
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
        if xrayActive.isSet { xrayPipeline.submit(sampleBuffer, orientation: .up) }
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
